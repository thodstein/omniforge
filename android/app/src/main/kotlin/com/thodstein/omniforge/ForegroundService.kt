package com.thodstein.omniforge

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat

/**
 * Фоновый сервис длительных задач OmniForge (Foreground Service, тип dataSync).
 *
 * Показывает неотклоняемое уведомление в канале [NotificationState.CHANNEL_ID]
 * («Задачи OmniForge») с заголовком, текстом и шкалой прогресса (если прогресс
 * задан). Управляется [Intent] с действиями [NotificationState.ACTION_START],
 * [NotificationState.ACTION_UPDATE] и [NotificationState.ACTION_STOP]; сервис
 * не перезапускается системой после принудительной остановки
 * (`START_NOT_STICKY`).
 */
class ForegroundService : Service() {
    private var foregroundStarted = false

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int,
    ): Int =
        when (commandForAction(intent?.action)) {
            Command.STOP -> {
                stopForegroundCompat()
                stopSelf()
                START_NOT_STICKY
            }
            Command.SHOW -> {
                val state =
                    NotificationState.resolve(
                        title = intent?.getStringExtra(NotificationState.EXTRA_TITLE),
                        text = intent?.getStringExtra(NotificationState.EXTRA_TEXT),
                        progress = readProgress(intent),
                    )
                val notification = buildNotification(state)
                val requestStart =
                    intent?.action != NotificationState.ACTION_UPDATE || !foregroundStarted
                if (showNotification(notification, requestStart)) {
                    START_NOT_STICKY
                } else {
                    foregroundStarted = false
                    stopSelf(startId)
                    START_NOT_STICKY
                }
            }
            Command.IGNORE -> {
                if (!foregroundStarted) stopSelf(startId)
                START_NOT_STICKY
            }
        }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // При свайпе задачи приложение и Flutter-движок завершаются: не оставляем
        // висящее foreground-уведомление о задачах, которые уже не выполняются.
        stopForegroundCompat()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        stopForegroundCompat()
        super.onDestroy()
    }

    private fun ensureNotificationChannel() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(NotificationState.CHANNEL_ID) != null) {
            return
        }
        val channel =
            NotificationChannel(
                NotificationState.CHANNEL_ID,
                NotificationState.CHANNEL_NAME,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = NotificationState.CHANNEL_DESCRIPTION
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            }
        manager.createNotificationChannel(channel)
    }

    private fun readProgress(intent: Intent?): Int? {
        if (intent == null || !intent.hasExtra(NotificationState.EXTRA_PROGRESS)) {
            return null
        }
        return intent.getIntExtra(NotificationState.EXTRA_PROGRESS, 0)
    }

    private fun buildNotification(state: NotificationState): Notification {
        val contentIntent =
            PendingIntent.getActivity(
                this,
                0,
                Intent(this, MainActivity::class.java).addFlags(
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP,
                ),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val stopIntent =
            Intent(this, ForegroundService::class.java)
                .setAction(NotificationState.ACTION_STOP)
        val stopPendingIntent =
            PendingIntent.getService(
                this,
                1,
                stopIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val builder =
            NotificationCompat
                .Builder(this, NotificationState.CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(state.title)
                .setContentText(state.text)
                .setContentIntent(contentIntent)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setSilent(true)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .addAction(
                    android.R.drawable.ic_menu_close_clear_cancel,
                    "Остановить",
                    stopPendingIntent,
                )
        val progress = state.progress
        if (progress != null) {
            builder.setProgress(100, progress, false)
        }
        return builder.build()
    }

    /** Запускает/обновляет foreground-уведомление; false при отказе системы. */
    private fun showNotification(
        notification: Notification,
        requestStart: Boolean,
    ): Boolean =
        try {
            if (requestStart || !foregroundStarted) {
                val foregroundType = foregroundTypeForApi(Build.VERSION.SDK_INT)
                if (foregroundType != null) {
                    startForeground(
                        NotificationState.NOTIFICATION_ID,
                        notification,
                        foregroundType,
                    )
                } else {
                    startForeground(NotificationState.NOTIFICATION_ID, notification)
                }
                foregroundStarted = true
            } else {
                val manager = getSystemService(NotificationManager::class.java)
                manager?.notify(NotificationState.NOTIFICATION_ID, notification)
            }
            true
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось показать foreground-уведомление задач", error)
            false
        }

    private fun stopForegroundCompat() {
        if (foregroundStarted) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            foregroundStarted = false
        }
    }

    /** Команда [onStartCommand], вычисленная из action Intent. */
    enum class Command {
        STOP,
        SHOW,
        IGNORE,
    }

    companion object {
        private const val TAG = "OmniForgeJobService"

        /** Тип foreground-сервиса для API 29+ (dataSync); `null` — для API 26–28. */
        fun foregroundTypeForApi(apiLevel: Int): Int? =
            if (apiLevel >= Build.VERSION_CODES.Q) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            } else {
                null
            }

        /** Разбирает action Intent сервиса: STOP/UPDATE/START или неизвестное. */
        fun commandForAction(action: String?): Command =
            when (action) {
                NotificationState.ACTION_STOP -> Command.STOP
                NotificationState.ACTION_START,
                NotificationState.ACTION_UPDATE,
                null,
                -> Command.SHOW
                else -> Command.IGNORE
            }

        /** Intent запуска новой фоновой задачи (действие START). */
        fun startIntent(
            context: Context,
            title: String?,
            text: String?,
            progress: Int?,
        ): Intent =
            Intent(context, ForegroundService::class.java).apply {
                action = NotificationState.ACTION_START
                putNotificationExtras(title, text, progress)
            }

        /** Intent обновления уведомления выполняющейся задачи (действие UPDATE). */
        fun updateIntent(
            context: Context,
            title: String?,
            text: String?,
            progress: Int?,
        ): Intent =
            Intent(context, ForegroundService::class.java).apply {
                action = NotificationState.ACTION_UPDATE
                putNotificationExtras(title, text, progress)
            }

        /** Intent остановки сервиса и удаления уведомления (действие STOP). */
        fun stopIntent(context: Context): Intent =
            Intent(context, ForegroundService::class.java).setAction(NotificationState.ACTION_STOP)

        private fun Intent.putNotificationExtras(
            title: String?,
            text: String?,
            progress: Int?,
        ) {
            if (title != null) putExtra(NotificationState.EXTRA_TITLE, title)
            if (text != null) putExtra(NotificationState.EXTRA_TEXT, text)
            if (progress != null) putExtra(NotificationState.EXTRA_PROGRESS, progress)
        }
    }
}
