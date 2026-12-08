package com.reiraku.relay

import android.Manifest
import android.content.ContentValues
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.Locale

/**
 * Publishes downloaded photos to the system gallery.
 *
 * Android 10+ inserts into MediaStore under Pictures/<album>, which needs no
 * storage permission. Android 9 and older fall back to the public Pictures
 * directory and need WRITE_EXTERNAL_STORAGE at runtime.
 */
class MainActivity : FlutterActivity() {
    private data class PendingSave(
        val sourcePath: String,
        val fileName: String,
        val album: String,
        val result: MethodChannel.Result,
    )

    private data class PendingDownloadNotification(
        val method: String,
        val arguments: Map<String, Any?>,
    )

    private val pendingSaves = mutableListOf<PendingSave>()
    private var requestingStoragePermission = false
    private var pendingNotification: PendingDownloadNotification? = null
    private var notificationPermissionRequested = false
    private var cameraWifiChannel: CameraWifiChannel? = null
    private var nfcPairingChannel: NfcPairingChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "saveImage") {
                    handleSaveImage(call, result)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DOWNLOAD_NOTIFICATION_CHANNEL,
        ).setMethodCallHandler(::handleDownloadNotification)

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, TRANSFER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                // Runs for the whole download queue: foreground importance plus
                // the wake and Wi-Fi locks, so a screen-off transfer is not
                // frozen or throttled. A refusal is not fatal; the queue still
                // runs in the foreground state it already had.
                "start" -> result.success(TransferService.start(this))
                "stop" -> {
                    TransferService.stop(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "relay/app_info").setMethodCallHandler { call, result ->
            if (call.method == "read") {
                readAppInfo(result)
            } else {
                result.notImplemented()
            }
        }
        cameraWifiChannel = CameraWifiChannel(applicationContext, messenger)
        nfcPairingChannel = NfcPairingChannel(this, messenger)
    }

    @Suppress("DEPRECATION")
    private fun readAppInfo(result: MethodChannel.Result) {
        try {
            val info = packageManager.getPackageInfo(packageName, 0)
            val buildNumber = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode.toString()
            } else {
                info.versionCode.toString()
            }
            result.success(
                mapOf(
                    "version" to info.versionName.orEmpty(),
                    "buildNumber" to buildNumber,
                    "buildHash" to getString(R.string.relay_build_hash),
                ),
            )
        } catch (error: PackageManager.NameNotFoundException) {
            result.error("package_not_found", error.message, null)
        }
    }

    private fun handleDownloadNotification(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "showProgress", "complete" -> {
                val arguments =
                    (call.arguments as? Map<*, *>)
                        ?.entries
                        ?.mapNotNull { entry ->
                            (entry.key as? String)?.let { key -> key to entry.value }
                        }
                        ?.toMap()
                        ?: emptyMap()
                if (!hasNotificationPermission()) {
                    // Ask once on Android 13+, and keep the latest state
                    // so the notification is correct when the user accepts
                    // (even if the queue finished while the dialog was open).
                    pendingNotification =
                        PendingDownloadNotification(call.method, arguments)
                    if (!notificationPermissionRequested) {
                        notificationPermissionRequested = true
                        requestPermissions(
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            REQUEST_POST_NOTIFICATIONS,
                        )
                    }
                    result.success(null)
                    return
                }
                pendingNotification = null
                postDownloadNotification(call.method, arguments)
                result.success(null)
            }
            "cancel" -> {
                pendingNotification = null
                LiveUpdateNotificationController(this).cancel()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun postDownloadNotification(
        method: String,
        arguments: Map<String, Any?>,
    ) {
        LiveUpdateNotificationController(this).show(
            method = method,
            completed = intArgument(arguments, "completed"),
            total = intArgument(arguments, "total"),
            percent = intArgument(arguments, "percent"),
            failed = intArgument(arguments, "failed"),
        )
    }

    private fun intArgument(
        arguments: Map<String, Any?>,
        key: String,
    ): Int = (arguments[key] as? Number)?.toInt() ?: 0

    private fun hasNotificationPermission(): Boolean =
        Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED

    private fun handleSaveImage(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val fileName = call.argument<String>("fileName")
        val album = call.argument<String>("album") ?: "Relay"
        if (sourcePath.isNullOrBlank() || fileName.isNullOrBlank()) {
            result.error("bad_args", "缺少照片路径或文件名", null)
            return
        }
        if (
            Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                PackageManager.PERMISSION_GRANTED
        ) {
            // Parallel downloads all wait for the same runtime permission;
            // every queued request is served by the single system prompt.
            pendingSaves.add(PendingSave(sourcePath, fileName, album, result))
            if (!requestingStoragePermission) {
                requestingStoragePermission = true
                requestPermissions(
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                    REQUEST_WRITE_STORAGE,
                )
            }
            return
        }
        saveImage(sourcePath, fileName, album, result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_POST_NOTIFICATIONS) {
            val pending = pendingNotification
            pendingNotification = null
            if (
                pending != null &&
                grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            ) {
                postDownloadNotification(pending.method, pending.arguments)
            }
            return
        }
        if (requestCode != REQUEST_WRITE_STORAGE) return
        requestingStoragePermission = false
        val pending = pendingSaves.toList()
        pendingSaves.clear()
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            for (save in pending) {
                saveImage(save.sourcePath, save.fileName, save.album, save.result)
            }
        } else {
            for (save in pending) {
                save.result.error("permission_denied", "没有相册写入权限", null)
            }
        }
    }

    override fun onDestroy() {
        // The engine is going away, so no Dart code is left to stop the queue.
        // Releasing the service here also drops its wake and Wi-Fi locks.
        TransferService.stop(this)
        cameraWifiChannel?.dispose()
        cameraWifiChannel = null
        nfcPairingChannel?.dispose()
        nfcPairingChannel = null
        for (save in pendingSaves) {
            save.result.error("cancelled", "保存已取消", null)
        }
        pendingSaves.clear()
        pendingNotification = null
        super.onDestroy()
    }

    private fun saveImage(
        sourcePath: String,
        fileName: String,
        album: String,
        result: MethodChannel.Result,
    ) {
        Thread {
            try {
                val saved = copyToGallery(File(sourcePath), fileName, album)
                runOnUiThread { result.success(saved) }
            } catch (error: SecurityException) {
                runOnUiThread {
                    result.error("permission_denied", "没有相册写入权限", error.message)
                }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error("save_failed", error.message ?: "保存到相册失败", null)
                }
            }
        }.start()
    }

    private fun copyToGallery(
        source: File,
        fileName: String,
        album: String,
    ): Map<String, Any> {
        if (!source.isFile) throw IOException("照片文件不存在")
        val mimeType = mimeTypeFor(fileName)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            copyToMediaStore(source, fileName, album, mimeType)
        } else {
            copyToLegacyPictures(source, fileName, album, mimeType)
        }
    }

    private fun copyToMediaStore(
        source: File,
        fileName: String,
        album: String,
        mimeType: String,
    ): Map<String, Any> {
        val resolver = contentResolver
        val values =
            ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
                put(MediaStore.Images.Media.MIME_TYPE, mimeType)
                put(
                    MediaStore.Images.Media.RELATIVE_PATH,
                    "${Environment.DIRECTORY_PICTURES}/$album",
                )
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val uri =
            resolver.insert(collection, values)
                ?: throw IOException("无法在系统相册中创建照片")
        try {
            val output =
                resolver.openOutputStream(uri)
                    ?: throw IOException("无法写入系统相册")
            output.use { stream ->
                source.inputStream().use { input -> input.copyTo(stream) }
            }
            val publish = ContentValues().apply {
                put(MediaStore.Images.Media.IS_PENDING, 0)
            }
            if (resolver.update(uri, publish, null, null) <= 0) {
                throw IOException("无法完成照片保存")
            }
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }
        return mapOf(
            "uri" to uri.toString(),
            "displayPath" to "相册/$album/$fileName",
        )
    }

    private fun copyToLegacyPictures(
        source: File,
        fileName: String,
        album: String,
        mimeType: String,
    ): Map<String, Any> {
        val pictures = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_PICTURES,
        )
        val directory = File(pictures, album)
        if (!directory.isDirectory && !directory.mkdirs()) {
            throw IOException("无法创建相册目录")
        }
        val target = uniqueFile(directory, fileName)
        source.inputStream().use { input ->
            target.outputStream().use { output -> input.copyTo(output) }
        }
        MediaScannerConnection.scanFile(
            this,
            arrayOf(target.absolutePath),
            arrayOf(mimeType),
            null,
        )
        return mapOf(
            "uri" to Uri.fromFile(target).toString(),
            "displayPath" to "相册/$album/${target.name}",
        )
    }

    private fun uniqueFile(directory: File, fileName: String): File {
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val extension = if (dot > 0) fileName.substring(dot) else ""
        for (index in 0 until 10000) {
            val name = if (index == 0) fileName else "$stem-$index$extension"
            val candidate = File(directory, name)
            if (!candidate.exists()) return candidate
        }
        throw IOException("相册目录中同名文件过多")
    }

    private fun mimeTypeFor(fileName: String): String =
        when (fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
            "png" -> "image/png"
            "heic", "heif" -> "image/heic"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            else -> "image/jpeg"
        }

    private companion object {
        const val CHANNEL = "iem/gallery"
        const val DOWNLOAD_NOTIFICATION_CHANNEL = "iem/download_notification"
        const val TRANSFER_CHANNEL = "iem/transfer"
        const val REQUEST_WRITE_STORAGE = 0x1E1
        const val REQUEST_POST_NOTIFICATIONS = 0x2E2
    }
}
