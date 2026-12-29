package app.sehra.audio

// Native playback for Sehra DJ on Android.
//
// The web UI keeps the real queue (same rules as the iPhone app). It hands this plugin the current
// song plus the songs coming up, and ExoPlayer plays through them on its own. That way music keeps
// going with the screen off even if the web view is asleep, and the lock screen and notification
// controls work. Whenever ExoPlayer moves to the next song it tells the web UI, which then sends a
// fresh list of what's coming up.
//
// Based on the approach of tauri-plugin-native-audio (MIT/Apache-2.0), reworked for a music queue.

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import app.tauri.annotation.Command
import app.tauri.annotation.InvokeArg
import app.tauri.annotation.TauriPlugin
import app.tauri.plugin.Invoke
import app.tauri.plugin.JSObject
import app.tauri.plugin.Plugin

private const val TAG = "SehraAudio"

@InvokeArg
class TrackArg {
    var id: String? = null
    var src: String? = null
    var title: String? = null
    var artist: String? = null
    var album: String? = null
    var artwork: String? = null
}

@InvokeArg
class LoadArgs {
    var items: Array<TrackArg>? = null
    var position: Double? = null
    var play: Boolean? = null
}

@InvokeArg
class UpcomingArgs {
    var items: Array<TrackArg>? = null
}

@InvokeArg
class SeekArgs {
    var position: Double? = null
}

@InvokeArg
class FlagArgs {
    var on: Boolean? = null
}

@InvokeArg
class VolumeArgs {
    var value: Double? = null
}

object AudioRuntime {
    val main = Handler(Looper.getMainLooper())
    var player: ExoPlayer? = null
        private set
    var sessionPlayer: Player? = null
        private set
    var session: MediaSession? = null
        private set
    private var appContext: Context? = null
    private var ticking = false

    private val tick = object : Runnable {
        override fun run() {
            emitState()
            if (player?.isPlaying == true) main.postDelayed(this, 500) else ticking = false
        }
    }

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            emitState()
            if (isPlaying && !ticking) { ticking = true; main.postDelayed(tick, 500) }
        }

        override fun onPlaybackStateChanged(playbackState: Int) = emitState()

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            // A new song started on its own (or from the notification's next button).
            if (mediaItem == null || reason == Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED) return
            val payload = JSObject()
            payload.put("id", mediaItem.mediaId)
            payload.put("reason", if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT) "repeat" else "advance")
            SehraAudioPlugin.send("advanced", payload)
            emitState()
        }

        override fun onPlayerError(error: PlaybackException) {
            Log.w(TAG, "playback error", error)
            val payload = JSObject()
            payload.put("message", error.errorCodeName)
            payload.put("id", player?.currentMediaItem?.mediaId)
            SehraAudioPlugin.send("error", payload)
            emitState()
        }
    }

    fun ensure(context: Context) {
        if (player != null) return
        val ctx = context.applicationContext
        appContext = ctx
        val attributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()
        val exo = ExoPlayer.Builder(ctx).build()
        exo.setAudioAttributes(attributes, true)
        exo.setHandleAudioBecomingNoisy(true)
        exo.setWakeMode(C.WAKE_MODE_NETWORK)
        exo.addListener(listener)
        player = exo

        // Previous and next on the lock screen, notification, headphones and car.
        val forwarding = object : ForwardingPlayer(exo) {
            override fun getAvailableCommands(): Player.Commands =
                super.getAvailableCommands().buildUpon()
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS)
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                    .add(Player.COMMAND_SEEK_TO_NEXT)
                    .add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                    .build()

            override fun isCommandAvailable(command: Int): Boolean = when (command) {
                Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
                Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> true
                else -> super.isCommandAvailable(command)
            }

            override fun seekToPrevious() = goPrevious()
            override fun seekToPreviousMediaItem() = goPrevious()
            override fun seekToNext() = goNext()
            override fun seekToNextMediaItem() = goNext()

            private fun goPrevious() {
                // Same as the app: more than 3 seconds in restarts the song, otherwise the app goes back one.
                if (exo.currentPosition > 3000) exo.seekTo(0) else action("previous")
            }

            private fun goNext() {
                if (exo.hasNextMediaItem()) exo.seekToNextMediaItem() else action("next")
            }
        }
        sessionPlayer = forwarding

        val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
        val pending = launch?.let {
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            PendingIntent.getActivity(ctx, 0, it, flags)
        }
        session = MediaSession.Builder(ctx, forwarding)
            .apply { if (pending != null) setSessionActivity(pending) }
            .build()
    }

    private fun action(name: String) {
        val payload = JSObject()
        payload.put("name", name)
        SehraAudioPlugin.send("action", payload)
    }

    private fun item(t: TrackArg): MediaItem? {
        val src = t.src?.trim().orEmpty()
        if (src.isEmpty()) return null
        val meta = MediaMetadata.Builder()
            .setTitle(t.title)
            .setArtist(t.artist)
            .setAlbumTitle(t.album)
            .setIsPlayable(true)
        t.artwork?.takeIf { it.isNotBlank() }?.let { runCatching { meta.setArtworkUri(Uri.parse(it)) } }
        return MediaItem.Builder()
            .setMediaId(t.id ?: src)
            .setUri(src)
            .setMediaMetadata(meta.build())
            .build()
    }

    fun load(context: Context, tracks: Array<TrackArg>, position: Double, play: Boolean) {
        ensure(context)
        val exo = player ?: return
        val items = tracks.mapNotNull { item(it) }
        if (items.isEmpty()) return
        exo.setMediaItems(items, 0, (position * 1000).toLong().coerceAtLeast(0))
        exo.prepare()
        if (play) play(context) else exo.playWhenReady = false
        emitState()
    }

    /** Replace everything after the current song, without interrupting it. */
    fun upcoming(context: Context, tracks: Array<TrackArg>) {
        ensure(context)
        val exo = player ?: return
        if (exo.mediaItemCount == 0) return
        val cur = exo.currentMediaItemIndex
        if (exo.mediaItemCount > cur + 1) exo.removeMediaItems(cur + 1, exo.mediaItemCount)
        if (cur > 0) exo.removeMediaItems(0, cur)
        exo.addMediaItems(tracks.mapNotNull { item(it) })
    }

    fun play(context: Context) {
        ensure(context)
        val exo = player ?: return
        startService(context)
        if (exo.playbackState == Player.STATE_IDLE) exo.prepare()
        if (exo.playbackState == Player.STATE_ENDED) exo.seekTo(0)
        exo.play()
    }

    fun pause() { player?.pause() }

    fun seek(position: Double) {
        player?.seekTo((position * 1000).toLong().coerceAtLeast(0))
        emitState()
    }

    fun repeatOne(on: Boolean) {
        player?.repeatMode = if (on) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
    }

    fun volume(v: Double) {
        player?.volume = v.toFloat().coerceIn(0f, 1f)
    }

    fun stop(context: Context) {
        player?.stop()
        player?.clearMediaItems()
        context.applicationContext.stopService(Intent(context.applicationContext, SehraAudioService::class.java))
        emitState()
    }

    private fun startService(context: Context) {
        val intent = Intent(context.applicationContext, SehraAudioService::class.java)
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.applicationContext.startForegroundService(intent)
            else context.applicationContext.startService(intent)
        }.onFailure { Log.w(TAG, "startService failed", it) }
    }

    fun emitState() {
        val exo = player ?: return
        val payload = JSObject()
        val dur = exo.duration
        payload.put("id", exo.currentMediaItem?.mediaId)
        payload.put("playing", exo.isPlaying)
        payload.put("wantsToPlay", exo.playWhenReady)
        payload.put("buffering", exo.playbackState == Player.STATE_BUFFERING)
        payload.put("ended", exo.playbackState == Player.STATE_ENDED)
        payload.put("position", exo.currentPosition / 1000.0)
        payload.put("duration", if (dur == C.TIME_UNSET) 0.0 else dur / 1000.0)
        SehraAudioPlugin.send("state", payload)
    }
}

@TauriPlugin
class SehraAudioPlugin(private val activity: Activity) : Plugin(activity) {
    init {
        active = this
    }

    private fun onMain(invoke: Invoke, block: () -> Unit) {
        AudioRuntime.main.post {
            runCatching(block)
                .onSuccess { invoke.resolve() }
                .onFailure { Log.w(TAG, "command failed", it); invoke.reject(it.message ?: "failed") }
        }
    }

    @Command
    fun load(invoke: Invoke) {
        val args = invoke.parseArgs(LoadArgs::class.java)
        askForNotifications()
        onMain(invoke) {
            AudioRuntime.load(activity, args.items ?: emptyArray(), args.position ?: 0.0, args.play ?: true)
        }
    }

    @Command
    fun upcoming(invoke: Invoke) {
        val args = invoke.parseArgs(UpcomingArgs::class.java)
        onMain(invoke) { AudioRuntime.upcoming(activity, args.items ?: emptyArray()) }
    }

    @Command
    fun play(invoke: Invoke) = onMain(invoke) { AudioRuntime.play(activity) }

    @Command
    fun pause(invoke: Invoke) = onMain(invoke) { AudioRuntime.pause() }

    @Command
    fun seek(invoke: Invoke) {
        val args = invoke.parseArgs(SeekArgs::class.java)
        onMain(invoke) { AudioRuntime.seek(args.position ?: 0.0) }
    }

    @Command
    fun repeat_one(invoke: Invoke) {
        val args = invoke.parseArgs(FlagArgs::class.java)
        onMain(invoke) { AudioRuntime.repeatOne(args.on ?: false) }
    }

    @Command
    fun volume(invoke: Invoke) {
        val args = invoke.parseArgs(VolumeArgs::class.java)
        onMain(invoke) { AudioRuntime.volume(args.value ?: 1.0) }
    }

    @Command
    fun stop(invoke: Invoke) = onMain(invoke) { AudioRuntime.stop(activity) }

    private fun askForNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        if (asked) return
        asked = true
        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 9612)
    }

    override fun onDestroy() {
        if (active === this) active = null
        super.onDestroy()
    }

    companion object {
        @Volatile
        private var active: SehraAudioPlugin? = null
        private var asked = false

        fun send(event: String, payload: JSObject) {
            val p = active ?: return
            p.activity.runOnUiThread { p.trigger(event, payload) }
        }
    }
}
