package com.goshawk.volleylive.stream

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log

/**
 * Foreground Service utrzymujący proces transmisji wideo RTMP, nagrywania lokalnego
 * oraz kanał sterowania P2P WebSocket przy życiu podczas wielogodzinnych meczów (~2,5h).
 * Zarządza blokadą CPU (PARTIAL_WAKE_LOCK) oraz blokadą Wi-Fi o niskim opóźnieniu.
 */
class BroadcastKeepAliveService : Service() {

    companion object {
        private const val TAG = "BroadcastKeepAlive"
        const val ACTION_START = "com.goshawk.volleylive.action.START_KEEP_ALIVE"
        const val ACTION_STOP = "com.goshawk.volleylive.action.STOP_KEEP_ALIVE"
        const val EXTRA_WITH_CAMERA_MIC = "withCameraMic"
        const val EXTRA_TITLE = "title"
        const val EXTRA_SUBTITLE = "subtitle"
        const val CHANNEL_ID = "volleylive_broadcast_keep_alive"
        const val NOTIFICATION_ID = 4102
        private const val WAKE_LOCK_TIMEOUT_MS = 4 * 60 * 60 * 1000L // 4 hours safety timeout

        @Volatile
        var isRunning: Boolean = false
            private set

        fun start(
            context: Context,
            withCameraMic: Boolean,
            title: String = "VolleyLive — Transmisja aktywna",
            subtitle: String = "Utrzymywanie ciągłości transmisji i sterowania P2P"
        ) {
            val intent = Intent(context, BroadcastKeepAliveService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_WITH_CAMERA_MIC, withCameraMic)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_SUBTITLE, subtitle)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to start BroadcastKeepAliveService: ${e.message}")
            }
        }

        fun stop(context: Context) {
            try {
                val intent = Intent(context, BroadcastKeepAliveService::class.java).apply {
                    action = ACTION_STOP
                }
                context.stopService(intent)
            } catch (e: Exception) {
                Log.w(TAG, "Failed to stop BroadcastKeepAliveService: ${e.message}")
            }
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            releaseLocks()
            stopForegroundCompat()
            isRunning = false
            stopSelf()
            return START_NOT_STICKY
        }

        val withCameraMic = intent?.getBooleanExtra(EXTRA_WITH_CAMERA_MIC, false) ?: false
        val title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
            ?: "VolleyLive — Transmisja aktywna"
        val subtitle = intent?.getStringExtra(EXTRA_SUBTITLE)?.takeIf { it.isNotBlank() }
            ?: "Utrzymywanie ciągłości transmisji i sterowania P2P"

        ensureNotificationChannel()
        val notification = buildNotification(title, subtitle)
        startForegroundSafely(notification, withCameraMic)
        acquireLocks()
        isRunning = true

        return START_STICKY
    }

    override fun onDestroy() {
        releaseLocks()
        stopForegroundCompat()
        isRunning = false
        super.onDestroy()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "Transmisja i sterowanie meczem",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Utrzymuje ciągłą transmisję wideo i łączność P2P podczas długich meczów."
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
                manager.createNotificationChannel(channel)
            }
        }
    }

    private fun buildNotification(title: String, subtitle: String): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = launchIntent?.let {
            PendingIntent.getActivity(this, 0, it, pendingFlags)
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setContentTitle(title)
            .setContentText(subtitle)
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setOngoing(true)
            .setOnlyAlertOnce(true)

        if (contentIntent != null) {
            builder.setContentIntent(contentIntent)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun startForegroundSafely(notification: Notification, withCameraMic: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val serviceType = resolveForegroundServiceType(withCameraMic)
            try {
                startForeground(NOTIFICATION_ID, notification, serviceType)
                return
            } catch (e: SecurityException) {
                Log.w(TAG, "startForeground with type=$serviceType denied (${e.message}), falling back to DATA_SYNC")
                try {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                    )
                    return
                } catch (fallbackEx: Exception) {
                    Log.e(TAG, "Fallback startForeground DATA_SYNC failed: ${fallbackEx.message}")
                }
            } catch (e: Exception) {
                Log.w(TAG, "startForeground warning: ${e.message}")
            }
        }
        @Suppress("DEPRECATION")
        startForeground(NOTIFICATION_ID, notification)
    }

    private fun resolveForegroundServiceType(withCameraMic: Boolean): Int {
        var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        if (withCameraMic && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val hasCamera = checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
            val hasAudio = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            if (hasCamera) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            }
            if (hasAudio) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
        }
        return type
    }

    @Synchronized
    private fun acquireLocks() {
        try {
            val pm = applicationContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm != null) {
                val lock = wakeLock ?: pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "VolleyLive:BroadcastCpuLock"
                ).apply {
                    setReferenceCounted(false)
                }.also { wakeLock = it }

                // Refresh timeout so a 2.5h+ match never expires mid-game
                if (lock.isHeld) {
                    lock.release()
                }
                lock.acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        } catch (e: Exception) {
            Log.w(TAG, "acquire WakeLock failed: ${e.message}")
        }

        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wm != null) {
                val wifiMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                val lock = wifiLock ?: wm.createWifiLock(wifiMode, "VolleyLive:BroadcastWifiLock").apply {
                    setReferenceCounted(false)
                }.also { wifiLock = it }

                if (!lock.isHeld) {
                    lock.acquire()
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "acquire WifiLock failed: ${e.message}")
        }
    }

    @Synchronized
    private fun releaseLocks() {
        try {
            wakeLock?.let {
                if (it.isHeld) it.release()
            }
        } catch (e: Exception) {
            Log.w(TAG, "release WakeLock warning: ${e.message}")
        } finally {
            wakeLock = null
        }

        try {
            wifiLock?.let {
                if (it.isHeld) it.release()
            }
        } catch (e: Exception) {
            Log.w(TAG, "release WifiLock warning: ${e.message}")
        } finally {
            wifiLock = null
        }
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {}
    }
}
