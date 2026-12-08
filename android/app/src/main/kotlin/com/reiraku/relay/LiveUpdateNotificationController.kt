package com.reiraku.relay

import android.annotation.TargetApi
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build

/** Renders the same sync batch as a Live Update or a standard progress notification. */
class LiveUpdateNotificationController(private val context: Context) {
    fun show(
        method: String,
        completed: Int,
        total: Int,
        percent: Int,
        failed: Int,
    ) {
        val notification = build(method, completed, total, percent, failed)
        notificationManager().notify(NOTIFICATION_ID, notification)
    }

    fun cancel() {
        notificationManager().cancel(NOTIFICATION_ID)
    }

    /**
     * Notification the transfer foreground service starts with, before the
     * first progress snapshot arrives.
     *
     * It uses the same channel and id as the progress notification so the
     * service does not add a second, permanent notification to the shade; the
     * Dart notifier then updates this one in place.
     */
    fun preparingNotification(): Notification = newBuilder()
        .setSmallIcon(R.drawable.ic_stat_iem)
        .setContentTitle("同步中")
        .setContentText("正在准备传输…")
        .setContentIntent(contentIntent())
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setShowWhen(false)
        .setCategory(Notification.CATEGORY_PROGRESS)
        .setProgress(0, 0, true)
        .setVisibility(Notification.VISIBILITY_PUBLIC)
        .build()

    private fun build(
        method: String,
        completed: Int,
        total: Int,
        percent: Int,
        failed: Int,
    ): Notification {
        val finished = method == "complete"
        val processed = (completed + failed).coerceAtMost(total)
        val remaining = (total - processed).coerceAtLeast(0)
        // Transfer progress can round to 100 while the last photo is still being saved.
        val barPercent = percent.coerceIn(0, 99)

        // The count leads, the percentage follows.
        val title = when {
            !finished -> "同步中"
            failed > 0 -> "未完成"
            remaining > 0 -> "已停止"
            else -> "已完成"
        }
        val content = when {
            !finished -> "$completed / $total 张 · $barPercent%"
            failed > 0 -> "$failed 张失败 · 已保存 $completed 张"
            remaining > 0 -> "$remaining 张未同步 · 已保存 $completed 张"
            else -> "已保存 $completed 张"
        }

        val builder = newBuilder()
            .setSmallIcon(R.drawable.ic_stat_iem)
            .setContentTitle(title)
            .setContentText(content)
            .setContentIntent(contentIntent())
            .setOngoing(!finished)
            .setAutoCancel(finished)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PUBLIC)

        if (!finished) {
            builder.setCategory(Notification.CATEGORY_PROGRESS)
            if (Build.VERSION.SDK_INT >= 36) {
                applyProgressStyle(builder, barPercent)
            } else {
                builder.setProgress(100, barPercent, false)
            }
        }
        return builder.build()
    }

    @TargetApi(36)
    private fun applyProgressStyle(builder: Notification.Builder, percent: Int) {
        builder
            .setStyle(
                Notification.ProgressStyle()
                    .setStyledByProgress(true)
                    .setProgress(percent)
                    .setProgressTrackerIcon(
                        Icon.createWithResource(context, R.drawable.ic_progress_download),
                    ),
            )
            .setShortCriticalText("$percent%")
        requestPromotion(builder)
    }

    @Suppress("DEPRECATION")
    private fun newBuilder(): Notification.Builder = if (Build.VERSION.SDK_INT >= 26) {
        ensureChannel()
        Notification.Builder(context, CHANNEL_ID)
    } else {
        Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
    }

    /// The promotion flag (Android 16 QPR1+) is newer than the app's compile
    /// SDK, so it is attached reflectively. On the original Android 16 release
    /// the progress style still renders; the system simply decides whether to
    /// promote it.
    private fun requestPromotion(builder: Notification.Builder) {
        try {
            val method = Notification.Builder::class.java.getMethod(
                "setRequestPromotedOngoing",
                java.lang.Boolean.TYPE,
            )
            method.invoke(builder, true)
        } catch (_: Exception) {
            // API 36.0 does not expose this flag.
        }
    }

    private fun contentIntent(): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            context,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    @TargetApi(26)
    private fun ensureChannel() {
        val manager = notificationManager()
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "照片同步",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "显示照片同步的总进度"
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        manager.createNotificationChannel(channel)
    }

    private fun notificationManager(): NotificationManager =
        context.getSystemService(NotificationManager::class.java)

    companion object {
        const val CHANNEL_ID = "iem_photo_sync"

        /** Shared by the progress notification and the foreground service. */
        const val NOTIFICATION_ID = 1001

        /** Notification the foreground transfer service starts with. */
        fun buildPreparing(context: Context): Notification =
            LiveUpdateNotificationController(context).preparingNotification()

        /** Plain notification used when the styled one cannot be built. */
        fun buildPlainPreparing(context: Context): Notification {
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                ensureChannelFor(context)
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
            }
            return builder
                .setSmallIcon(R.drawable.ic_stat_iem)
                .setContentTitle("同步中")
                .setContentText("正在准备传输…")
                .setOngoing(true)
                .setProgress(0, 0, true)
                .build()
        }

        @TargetApi(26)
        private fun ensureChannelFor(context: Context) {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(CHANNEL_ID) != null) return
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "照片同步",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "显示照片同步的总进度"
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                },
            )
        }
    }
}
