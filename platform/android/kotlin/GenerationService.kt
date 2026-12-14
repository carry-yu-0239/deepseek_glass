package com.carryyu.glassseek.deepseek_glass

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.IBinder

/** Keep the in-process Dart streams eligible to finish while the app is backgrounded. */
class GenerationService : Service() {
    data class Status(
        val returnActivity: String,
        val started: Long = SystemClock.elapsedRealtime(),
        val stage: String = "正在生成",
        val characters: Int? = null,
    )

    private val watchdog = Handler(Looper.getMainLooper())
    private var lastStartId = 0
    private val active = linkedMapOf<String, Status>()
    private val notifications: NotificationManager
        get() = getSystemService(NotificationManager::class.java)

    override fun onCreate() {
        super.onCreate()
        running = true
        if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(
                NotificationChannel(PROGRESS_CHANNEL, "生成进度", NotificationManager.IMPORTANCE_LOW)
            )
            notifications.createNotificationChannel(
                NotificationChannel(COMPLETE_CHANNEL, "回复通知", NotificationManager.IMPORTANCE_DEFAULT)
            )
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        val id = intent?.getStringExtra(SESSION)
        if (id.isNullOrBlank()) {
            if (active.isEmpty()) stopSelf(startId)
            return START_NOT_STICKY
        }

        when (intent.action) {
            START -> {
                if (id !in active) {
                    val destination = intent.getStringExtra(RETURN_ACTIVITY)
                    if (destination.isNullOrBlank()) {
                        if (active.isEmpty()) stopSelf(startId)
                        return START_NOT_STICKY
                    }
                    val status = Status(destination)
                    active[id] = status
                    watchdog.postDelayed({
                        if (active[id]?.started == status.started) {
                            active.remove(id)
                            if (active.isEmpty()) {
                                stopForeground(STOP_FOREGROUND_REMOVE)
                                stopSelf(lastStartId)
                            } else {
                                updateActive()
                            }
                        }
                    }, GENERATION_DEADLINE_MS)
                }
                val n = activeNotification()
                try {
                    if (Build.VERSION.SDK_INT >= 29) {
                        startForeground(PROGRESS_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                    } else {
                        startForeground(PROGRESS_ID, n)
                    }
                } catch (_: RuntimeException) {
                    stopSelf(startId)
                }
            }
            UPDATE -> {
                val last = active[id]
                if (last != null) {
                    val stage = when (intent.getStringExtra(STAGE)) {
                        "thinking" -> "正在思考"
                        "searching" -> "正在搜索"
                        else -> "正在生成"
                    }
                    val characters = intent.getIntExtra(CHARACTERS, -1)
                    active[id] = last.copy(stage = stage, characters = characters.takeIf { it >= 0 } ?: last.characters)
                    updateActive()
                } else if (active.isEmpty()) stopSelf(startId)
            }
            FINISH -> {
                val existed = active.remove(id)
                if (existed != null && !appVisible) sendCompletion(id, existed.returnActivity, intent.getBooleanExtra(SUCCEEDED, false))
                if (active.isEmpty()) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf(startId)
                } else {
                    updateActive()
                }
            }
        }
        return START_NOT_STICKY
    }

    // Android 15 imposes a platform deadline for data-sync foreground services.
    // Chat requests have a shorter application deadline and are not restarted.
    override fun onTimeout(startId: Int, fgsType: Int) {
        active.clear()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        active.clear()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        active.clear()
        running = false
        watchdog.removeCallbacksAndMessages(null)
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun activeNotification(): Notification {
        val (id, status) = active.entries.last()
        val title = if (active.size == 1) status.stage else "${active.size} 条对话生成中"
        val description = if (active.size == 1 && status.characters != null) {
            "已生成 ${status.characters} 字符"
        } else null
        return builder(PROGRESS_CHANNEL)
            .setSmallIcon(android.R.drawable.ic_popup_sync)
            .setContentTitle(title)
            .setContentText(description)
            .setContentIntent(openSession(id, status.returnActivity))
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setProgress(0, 0, true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
    }

    private fun updateActive() {
        if (active.isNotEmpty()) safelyNotify(PROGRESS_ID, activeNotification())
    }

    private fun sendCompletion(id: String, returnActivity: String, succeeded: Boolean) {
        val title = if (succeeded) "回复已完成" else "生成已结束"
        val n = builder(COMPLETE_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle(title)
            .setContentIntent(openSession(id, returnActivity))
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
        safelyNotify(id, COMPLETION_ID, n)
    }

    private fun builder(channel: String): Notification.Builder {
        @Suppress("DEPRECATION")
        return if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel) else Notification.Builder(this)
    }

    private fun openSession(id: String, returnActivity: String): PendingIntent {
        val target = Intent().setClassName(this, returnActivity)
            .setAction(OPEN)
            .putExtra(SESSION, id)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        return PendingIntent.getActivity(this, id.hashCode(), target, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun safelyNotify(id: Int, n: Notification) {
        try { notifications.notify(id, n) } catch (_: SecurityException) { }
    }

    private fun safelyNotify(tag: String, id: Int, n: Notification) {
        try { notifications.notify(tag, id, n) } catch (_: SecurityException) { }
    }

    companion object {
        private const val PROGRESS_CHANNEL = "glassseek_generation"
        private const val COMPLETE_CHANNEL = "glassseek_completion"
        private const val PROGRESS_ID = 301
        private const val COMPLETION_ID = 302
        private const val GENERATION_DEADLINE_MS = 12L * 60L * 1000L

        const val RETURN_ACTIVITY = "glassseek.generation.RETURN_ACTIVITY"
        const val START = "glassseek.generation.START"
        const val UPDATE = "glassseek.generation.UPDATE"
        const val FINISH = "glassseek.generation.FINISH"
        const val OPEN = "glassseek.generation.OPEN"
        const val SESSION = "session"
        const val STAGE = "stage"
        const val CHARACTERS = "characters"
        const val SUCCEEDED = "succeeded"

        @Volatile var running = false
            private set
        @Volatile var appVisible = false
    }
}
