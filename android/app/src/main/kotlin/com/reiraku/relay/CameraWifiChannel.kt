package com.reiraku.relay

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiConfiguration
import android.net.wifi.SupplicantState
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Joins the camera access point and keeps the Dart process on that network.
 *
 * Android 10+ uses [WifiNetworkSpecifier], which shows a system confirmation
 * dialog and creates an app-private network. The request must stay registered
 * for the app to keep the network, so the callback is retained until the next
 * join or an explicit disconnect. Android 9 and older fall back to the legacy
 * [WifiConfiguration] API.
 *
 * The Wi-Fi password is stored in a Keystore AES/GCM encrypted preference, not
 * in the Dart settings file.
 */
class CameraWifiChannel(
    context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL)
    private val connectivity =
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val wifiManager =
        appContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs =
        appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var pendingResult: MethodChannel.Result? = null
    private var boundNetwork: Network? = null
    private var joined = false

    /// Re-asserts the process binding while a transfer is running.
    ///
    /// `bindProcessToNetwork` is the only thing keeping Dart sockets on the
    /// camera AP, and the framework can silently drop it when the app looks
    /// idle. Re-binding is deliberately slow (20 s) and only happens when the
    /// binding is actually gone: calling it on a healthy link makes the
    /// framework re-evaluate the specifier request, which is what dropped the
    /// camera network roughly once a minute before.
    private val keepAliveHandler = Handler(Looper.getMainLooper())
    private var keepAliveScheduled = false
    private val keepAliveTick = object : Runnable {
        override fun run() {
            val target = boundNetwork
            if (target == null) {
                keepAliveScheduled = false
                return
            }
            val current = try {
                connectivity.boundNetworkForProcess
            } catch (_: Exception) {
                null
            }
            if (current != target) {
                try {
                    connectivity.bindProcessToNetwork(target)
                    Log.i(TAG, "重新绑定到相机网络 $target")
                } catch (_: Exception) {
                    // The request may have been released; the next join rebuilds it.
                }
            }
            keepAliveHandler.postDelayed(this, KEEP_ALIVE_INTERVAL_MS)
        }
    }

    init {
        channel.setMethodCallHandler(this)
        active = this
    }

    /** Process-wide handle so the transfer service can keep the link alive. */
    fun startBindingKeepAlive() {
        if (keepAliveScheduled || boundNetwork == null) return
        keepAliveScheduled = true
        keepAliveHandler.postDelayed(keepAliveTick, KEEP_ALIVE_INTERVAL_MS)
        Log.i(TAG, "已开启相机网络保活（每 ${KEEP_ALIVE_INTERVAL_MS / 1000}s，仅按需重绑）")
    }

    fun stopBindingKeepAlive() {
        if (!keepAliveScheduled) return
        keepAliveScheduled = false
        keepAliveHandler.removeCallbacks(keepAliveTick)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "capabilities" ->
                result.success(
                    mapOf(
                        "wifiJoin" to true,
                        "secureStorage" to true,
                        // ACTION_WIFI_SETTINGS opens the network list.
                        "wifiSettings" to true,
                    ),
                )
            "currentWifi" -> result.success(currentWifi())
            "joinWifi" -> {
                val ssid = call.argument<String>("ssid")?.trim().orEmpty()
                val password = call.argument<String>("password").orEmpty()
                val timeoutMs = call.argument<Int>("timeoutMs") ?: 30_000
                if (ssid.isEmpty()) {
                    result.success(failure("INVALID_SSID", "缺少相机 Wi-Fi 名称"))
                } else {
                    joinWifi(ssid, password, timeoutMs, result)
                }
            }
            "disconnectWifi" -> {
                releaseNetwork()
                result.success(null)
            }
            "openWifiSettings" -> {
                openWifiSettings()
                result.success(null)
            }
            "openSettingsHome" -> result.success(openSettingsHome())
            "saveSecret" -> {
                val ssid = call.argument<String>("ssid")
                val password = call.argument<String>("password")
                if (ssid.isNullOrBlank() || password == null) {
                    result.success(false)
                } else {
                    result.success(saveSecret(ssid, password))
                }
            }
            "loadSecret" -> {
                val ssid = call.argument<String>("ssid")
                result.success(if (ssid.isNullOrBlank()) null else loadSecret(ssid))
            }
            "deleteSecret" -> {
                val ssid = call.argument<String>("ssid")
                if (ssid.isNullOrBlank()) {
                    result.success(false)
                } else {
                    prefs.edit().remove(secretKey(ssid)).apply()
                    result.success(true)
                }
            }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        if (active === this) active = null
        stopBindingKeepAlive()
        channel.setMethodCallHandler(null)
        releaseNetwork()
    }

    private fun joinWifi(
        ssid: String,
        password: String,
        timeoutMs: Int,
        result: MethodChannel.Result,
    ) {
        // Supersede any previous request (for example one the user just
        // cancelled in Dart) instead of rejecting the retry as BUSY.
        releaseNetwork()
        pendingResult = result
        joined = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            joinWithSpecifier(ssid, password, timeoutMs)
        } else {
            joinWithLegacyConfiguration(ssid, password)
        }
    }

    private fun joinWithSpecifier(ssid: String, password: String, timeoutMs: Int) {
        if (password.isNotEmpty() && password.length !in 8..63) {
            finish(failure("INVALID_PASSWORD", "Wi-Fi 密码长度应为 8–63 位"))
            return
        }
        val specifierBuilder = WifiNetworkSpecifier.Builder().setSsid(ssid)
        if (password.isNotEmpty()) {
            specifierBuilder.setWpa2Passphrase(password)
        }
        val request =
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .setNetworkSpecifier(specifierBuilder.build())
                .build()

        val callback =
            object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    if (networkCallback !== this) return
                    val bound =
                        try {
                            connectivity.bindProcessToNetwork(network)
                        } catch (_: Exception) {
                            false
                        }
                    boundNetwork = network
                    joined = bound
                    if (bound) {
                        if (TransferService.isRunning) startBindingKeepAlive()
                        finish(
                            mapOf(
                                "ok" to true,
                                "linkUp" to true,
                                "ssid" to readSsid(),
                            ),
                        )
                    } else {
                        finish(failure("BIND_FAILED", "已连接相机 Wi-Fi，但无法绑定到该网络。"))
                    }
                }

                override fun onUnavailable() {
                    if (networkCallback !== this) return
                    networkCallback = null
                    joined = false
                    finish(failure("USER_CANCELLED", "未能连接到相机 Wi-Fi（可能已取消或没找到相机）。"))
                }

                override fun onLost(network: Network) {
                    if (networkCallback !== this) return
                    if (boundNetwork == network) {
                        boundNetwork = null
                        joined = false
                        try {
                            connectivity.bindProcessToNetwork(null)
                        } catch (_: Exception) {
                            // The process may already be unbound.
                        }
                    }
                }
            }

        networkCallback = callback
        try {
            connectivity.requestNetwork(request, callback, timeoutMs)
        } catch (error: SecurityException) {
            Log.e(TAG, "requestNetwork denied for $ssid", error)
            networkCallback = null
            finish(securityFailure(error))
        } catch (error: Exception) {
            Log.e(TAG, "requestNetwork failed for $ssid", error)
            networkCallback = null
            finish(failure("JOIN_FAILED", error.message ?: "请求连接相机 Wi-Fi 失败。"))
        }
    }

    @Suppress("DEPRECATION")
    private fun joinWithLegacyConfiguration(ssid: String, password: String) {
        if (password.isNotEmpty() && password.length !in 8..63) {
            finish(failure("INVALID_PASSWORD", "Wi-Fi 密码长度应为 8–63 位"))
            return
        }
        try {
            val configuration =
                WifiConfiguration().apply {
                    SSID = "\"$ssid\""
                    if (password.isNotEmpty()) {
                        preSharedKey = "\"$password\""
                        allowedKeyManagement.set(WifiConfiguration.KeyMgmt.WPA_PSK)
                    } else {
                        allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE)
                    }
                }
            val networkId = wifiManager.addNetwork(configuration)
            if (networkId < 0) {
                finish(failure("SSID_NOT_FOUND", "没有找到相机 Wi-Fi，请确认相机已开启发送图片模式。"))
                return
            }
            wifiManager.disconnect()
            wifiManager.enableNetwork(networkId, true)
            wifiManager.reconnect()
        } catch (_: SecurityException) {
            finish(failure("PERMISSION_DENIED", "需要位置权限才能连接相机 Wi-Fi。"))
            return
        } catch (error: Exception) {
            finish(failure("JOIN_FAILED", error.message ?: "连接相机 Wi-Fi 失败。"))
            return
        }

        Thread {
            val deadline = System.currentTimeMillis() + 20_000
            while (System.currentTimeMillis() < deadline) {
                if (isWifiConnected()) {
                    val network =
                        connectivity.allNetworks.firstOrNull { candidate ->
                            connectivity
                                .getNetworkCapabilities(candidate)
                                ?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                        }
                    if (network != null) {
                        try {
                            connectivity.bindProcessToNetwork(network)
                            boundNetwork = network
                            joined = true
                        } catch (_: Exception) {
                            // The network is still usable through the system.
                        }
                    }
                    if (TransferService.isRunning) startBindingKeepAlive()
                    finish(
                        mapOf(
                            "ok" to true,
                            "linkUp" to true,
                            "ssid" to readSsid(),
                        ),
                    )
                    return@Thread
                }
                try {
                    Thread.sleep(500)
                } catch (_: InterruptedException) {
                    return@Thread
                }
            }
            finish(failure("TIMEOUT", "连接相机 Wi-Fi 超时，请靠近相机后重试。"))
        }.start()
    }

    private fun releaseNetwork() {
        stopBindingKeepAlive()
        networkCallback?.let { callback ->
            try {
                connectivity.unregisterNetworkCallback(callback)
            } catch (_: Exception) {
                // Already released by the system.
            }
        }
        networkCallback = null
        boundNetwork = null
        joined = false
        try {
            connectivity.bindProcessToNetwork(null)
        } catch (_: Exception) {
            // Nothing was bound.
        }
        val pending = pendingResult
        pendingResult = null
        if (pending != null) {
            mainHandler.post { pending.success(failure("CANCELLED", "连接已取消")) }
        }
    }

    private fun finish(payload: Map<String, Any?>) {
        val result = pendingResult ?: return
        pendingResult = null
        mainHandler.post { result.success(payload) }
    }

    private fun failure(code: String, message: String): Map<String, Any?> =
        mapOf(
            "ok" to false,
            "errorCode" to code,
            "message" to message,
        )

    /**
     * ConnectivityService reports several unrelated preconditions as a
     * SecurityException. Inspect its message so the page can point at the real
     * cause instead of always blaming the location permission.
     */
    private fun securityFailure(error: SecurityException): Map<String, Any?> {
        val detail = error.message.orEmpty()
        return when {
            detail.contains("CHANGE_NETWORK_STATE", ignoreCase = true) ->
                failure(
                    "NETWORK_STATE_PERMISSION_DENIED",
                    "当前安装包缺少网络连接权限，请安装最新版本后重试。",
                )
            detail.contains("Location mode is disabled", ignoreCase = true) ->
                failure("LOCATION_DISABLED", "请先打开系统定位服务，再连接相机 Wi-Fi。")
            detail.contains("Fine Location", ignoreCase = true) ->
                failure(
                    "LOCATION_PERMISSION_DENIED",
                    "请把本应用的位置权限设为“精确位置”，再连接相机 Wi-Fi。",
                )
            detail.contains("nearby devices", ignoreCase = true) ->
                failure(
                    "NEARBY_PERMISSION_DENIED",
                    "请在系统设置中允许本应用使用“附近的设备”，再连接相机 Wi-Fi。",
                )
            else ->
                failure(
                    "PERMISSION_DENIED",
                    "系统拒绝了 Wi-Fi 连接请求，请检查附近设备、精确位置和定位开关。",
                )
        }
    }

    @Suppress("DEPRECATION")
    private fun currentWifi(): Map<String, Any?> {
        val wifiEnabled =
            try {
                wifiManager.isWifiEnabled
            } catch (_: Exception) {
                false
            }

        val activeNetwork =
            try {
                connectivity.activeNetwork
            } catch (_: Exception) {
                null
            }
        val activeCapabilities =
            activeNetwork?.let { network ->
                try {
                    connectivity.getNetworkCapabilities(network)
                } catch (_: Exception) {
                    null
                }
            }
        val boundCapabilities =
            boundNetwork?.let { network ->
                try {
                    connectivity.getNetworkCapabilities(network)
                } catch (_: Exception) {
                    null
                }
            }
        val vpnActive =
            activeCapabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        val wifiTransport =
            activeCapabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true ||
                boundCapabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        val linkUp = wifiTransport || (joined && boundNetwork != null) || isWifiConnected()
        return mapOf(
            "linkUp" to linkUp,
            "ssid" to if (linkUp) readSsid() else null,
            "wifiEnabled" to wifiEnabled,
            "vpnActive" to vpnActive,
        )
    }

    @Suppress("DEPRECATION")
    private fun isWifiConnected(): Boolean {
        return try {
            wifiManager.connectionInfo?.supplicantState == SupplicantState.COMPLETED
        } catch (_: Exception) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun readSsid(): String? {
        return try {
            val raw = wifiManager.connectionInfo?.ssid ?: return null
            val cleaned = raw.trim().trim('"')
            if (cleaned.isEmpty() || cleaned == "<unknown ssid>" || cleaned == "0x") {
                null
            } else {
                cleaned
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Opens the main Settings screen. */
    private fun openSettingsHome(): Boolean {
        return try {
            val intent =
                Intent(Settings.ACTION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun openWifiSettings() {
        try {
            val intent =
                Intent(Settings.ACTION_WIFI_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
        } catch (_: Exception) {
            // Some OEM builds do not expose the Wi-Fi settings activity.
        }
    }

    private fun saveSecret(ssid: String, password: String): Boolean {
        return try {
            val key = getOrCreateKey()
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val encrypted = cipher.doFinal(password.toByteArray(Charsets.UTF_8))
            val payload = Base64.encodeToString(cipher.iv + encrypted, Base64.NO_WRAP)
            prefs.edit().putString(secretKey(ssid), payload).apply()
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun loadSecret(ssid: String): String? {
        return try {
            val payload = prefs.getString(secretKey(ssid), null) ?: return null
            val bytes = Base64.decode(payload, Base64.NO_WRAP)
            if (bytes.size < 13) return null
            val iv = bytes.copyOfRange(0, 12)
            val encrypted = bytes.copyOfRange(12, bytes.size)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(encrypted), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    private fun secretKey(ssid: String): String =
        Base64.encodeToString(ssid.toByteArray(Charsets.UTF_8), Base64.NO_WRAP)

    private fun getOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        val existing = keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry
        if (existing != null) return existing.secretKey
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }

    companion object {
        /**
         * The live instance. The transfer service uses it to hold the camera
         * network binding open while the screen is off.
         */
        @Volatile
        var active: CameraWifiChannel? = null
            private set

        private const val TAG = "CameraWifiChannel"
        private const val CHANNEL = "iem/pairing"
        private const val PREFS_NAME = "iem_pairing_secrets"
        private const val KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "iem_pairing_key"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val KEEP_ALIVE_INTERVAL_MS = 20_000L
    }
}
