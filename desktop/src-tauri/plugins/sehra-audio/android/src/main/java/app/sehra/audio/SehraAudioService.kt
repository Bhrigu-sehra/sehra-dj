package app.sehra.audio

// Keeps Sehra DJ alive while music plays with the screen off, and shows the
// media notification (artwork, title, previous / play-pause / next) that also
// drives the lock screen controls.

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import androidx.media3.common.Player
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.ui.PlayerNotificationManager
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

private const val NOTIFICATION_ID = 9611
private const val CHANNEL_SUFFIX = ".playback"

class SehraAudioService : MediaSessionService() {
    private var notifications: PlayerNotificationManager? = null
    private val loader = Executors.newSingleThreadExecutor()
    private var artUri: Uri? = null
    private var artBitmap: Bitmap? = null

    override fun onCreate() {
        super.onCreate()
        AudioRuntime.ensure(applicationContext)
        setupNotifications()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = AudioRuntime.session

    override fun onUpdateNotification(session: MediaSession, startInForegroundRequired: Boolean) {
        // PlayerNotificationManager below owns the notification.
    }

    override fun onTaskRemoved(rootIntent: android.content.Intent?) {
        // Swiping the app away while paused stops everything; while playing, music keeps going.
        if (AudioRuntime.player?.isPlaying != true) {
            AudioRuntime.player?.stop()
            stopSelf()
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        notifications?.setPlayer(null)
        notifications = null
        loader.shutdownNow()
        super.onDestroy()
    }

    private fun setupNotifications() {
        val player = AudioRuntime.sessionPlayer ?: return
        val session = AudioRuntime.session ?: return
        if (notifications != null) return
        ensureChannel()

        notifications = PlayerNotificationManager.Builder(this, NOTIFICATION_ID, channelId())
            .setMediaDescriptionAdapter(object : PlayerNotificationManager.MediaDescriptionAdapter {
                override fun getCurrentContentTitle(player: Player): CharSequence =
                    player.mediaMetadata.title ?: "Sehra DJ"

                override fun createCurrentContentIntent(player: Player): PendingIntent? = session.sessionActivity

                override fun getCurrentContentText(player: Player): CharSequence? = player.mediaMetadata.artist

                override fun getCurrentLargeIcon(player: Player, callback: PlayerNotificationManager.BitmapCallback): Bitmap? {
                    val uri = player.mediaMetadata.artworkUri ?: return null
                    if (uri == artUri && artBitmap != null) return artBitmap
                    artUri = uri
                    artBitmap = null
                    loader.execute {
                        val bmp = runCatching {
                            val conn = URL(uri.toString()).openConnection() as HttpURLConnection
                            conn.connectTimeout = 8000
                            conn.readTimeout = 8000
                            conn.inputStream.use { BitmapFactory.decodeStream(it) }
                        }.getOrNull()
                        if (bmp != null && uri == artUri) {
                            artBitmap = bmp
                            AudioRuntime.main.post { callback.onBitmap(bmp) }
                        }
                    }
                    return null
                }
            })
            .setNotificationListener(object : PlayerNotificationManager.NotificationListener {
                override fun onNotificationPosted(notificationId: Int, notification: Notification, ongoing: Boolean) {
                    if (ongoing) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            startForeground(notificationId, notification, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
                        } else {
                            startForeground(notificationId, notification)
                        }
                    } else {
                        stopForegroundCompat(false)
                    }
                }

                override fun onNotificationCancelled(notificationId: Int, dismissedByUser: Boolean) {
                    stopForegroundCompat(true)
                    stopSelf()
                }
            })
            .build()
            .apply {
                setMediaSessionToken(session.platformToken)
                setUsePlayPauseActions(true)
                setUsePreviousAction(true)
                setUseNextAction(true)
                setUsePreviousActionInCompactView(true)
                setUseNextActionInCompactView(true)
                setUseFastForwardAction(false)
                setUseRewindAction(false)
                setUseStopAction(false)
                setSmallIcon(smallIcon())
                setPlayer(player)
            }
    }

    private fun channelId() = "$packageName$CHANNEL_SUFFIX"

    private fun smallIcon(): Int {
        val id = resources.getIdentifier("ic_notification", "drawable", packageName)
        return if (id != 0) id else android.R.drawable.ic_media_play
    }

    private fun stopForegroundCompat(remove: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(if (remove) Service.STOP_FOREGROUND_REMOVE else Service.STOP_FOREGROUND_DETACH)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(remove)
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(channelId()) != null) return
        val channel = NotificationChannel(channelId(), "Now playing", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Music controls"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }
}
