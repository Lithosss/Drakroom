package com.reiraku.relay

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log

/**
 * Keeps a photo transfer alive once the screen is off.
 *
 * Three separate things have to stay up:
 *
 * - the process: a `dataSync` foreground service raises its importance so the
 *   framework cannot freeze it in the background;
 * - the CPU: a partial wake lock stops the device from suspending between
 *   chunk reads (the lock is bounded and also guards against a leaked service);
 * - the Wi-Fi radio: a high-performance Wi-Fi lock keeps the radio out of power
 *   save, which otherwise adds seconds of latency or drops the camera AP during
 *   a large NEF transfer.
 *
 * The camera AP itself is kept bound in [CameraWifiChannel]; this service asks
 * it to run its re-bind keep-alive for as long as the transfer runs.
 *
 * The notification uses the same channel and id as the progress notification
 * ([LiveUpdateNotificationController]), so the foreground service does not add
 * a second permanent entry to the shade: Dart updates the same notification
 * with real progress.
 */
class TransferService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private val timeoutHandler = Handler(Looper.getMainLooper())
    private val timeoutRunnable = Runnable {
        Log.w(TAG, "传输服务超过 ${MAX_RUN_MS / 60_000} 分钟，自动停止以释放锁")
        stopSelf()
    }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        acquireLocks()
        CameraWifiChannel.active?.startBindingKeepAlive()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // A malformed vendor notification must not take the service (and its
        // wake lock) down with it; the plain one still satisfies startForeground.
        val notification: Notification = runCatching {
            LiveUpdateNotificationController.buildPreparing(this)
        }.getOrElse { error ->
            Log.w(TAG, "构建传输通知失败: ${error.message}")
            LiveUpdateNotificationController.buildPlainPreparing(this)
        }
        try {
            startForeground(LiveUpdateNotificationController.NOTIFICATION_ID, notification)
        } catch (error: Exception) {
            // Android 12+ can refuse a foreground start from the background.
            // The transfer then continues without the lock instead of failing.
            Log.w(TAG, "startForeground 被拒绝: ${error.message}")
            stopSelf()
            return START_NOT_STICKY
        }
        timeoutHandler.removeCallbacks(timeoutRunnable)
        timeoutHandler.postDelayed(timeoutRunnable, MAX_RUN_MS)
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        timeoutHandler.removeCallbacks(timeoutRunnable)
        CameraWifiChannel.active?.stopBindingKeepAlive()
        // Detach rather than remove: the progress notifier posts the completed
        // summary just before the queue drains, and the user should still see
        // "已保存 N 张" after the service goes away. A cancelled batch has
        // already removed the notification, so detaching is a no-op there.
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_DETACH)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(false)
            }
        }
        releaseLocks()
        isRunning = false
        super.onDestroy()
    }

    private fun acquireLocks() {
        try {
            val power = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG).apply {
                setReferenceCounted(false)
                acquire(WAKE_LOCK_MS)
            }
        } catch (error: Exception) {
            Log.w(TAG, "获取唤醒锁失败: ${error.message}")
        }
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            wifiLock = wifi.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, WIFI_LOCK_TAG).apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (error: Exception) {
            Log.w(TAG, "获取 Wi-Fi 锁失败: ${error.message}")
        }
    }

    private fun releaseLocks() {
        runCatching { wakeLock?.release() }
        runCatching { wifiLock?.release() }
        wakeLock = null
        wifiLock = null
    }

    companion object {
        private const val TAG = "TransferService"

        /** Longer than any plausible camera card; the timeout is a leak guard. */
        private const val MAX_RUN_MS = 4L * 60L * 60L * 1000L
        private const val WAKE_LOCK_MS = MAX_RUN_MS
        private const val WAKE_LOCK_TAG = "relay:transfer"
        private const val WIFI_LOCK_TAG = "relay:transfer:wifi"

        @Volatile
        var isRunning: Boolean = false
            private set

        /**
         * Starts the service, returning false when the platform refuses a
         * foreground start (for example Android 12+ from the background).
         * The caller keeps downloading either way.
         */
        fun start(context: Context): Boolean = try {
            val intent = Intent(context, TransferService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            true
        } catch (error: Exception) {
            Log.w(TAG, "无法启动传输服务: ${error.message}")
            false
        }

        fun stop(context: Context) {
            runCatching { context.stopService(Intent(context, TransferService::class.java)) }
        }
    }
}
