package com.sehra.cam

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.content.ContextCompat
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.io.File
import java.net.URLEncoder
import java.util.concurrent.TimeUnit

/**
 * Optional voice module (off by default). The phone is only a microphone and a speaker:
 * it streams 16 kHz mono PCM to the voice service on the NAS over a WebSocket and plays the
 * WAV replies it gets back. Wake word, speech recognition and answers all happen on the NAS.
 */
class VoiceClient(private val svc: CameraService) {

    companion object {
        private const val TAG = "VoiceClient"
        private const val RATE = 16000
        private const val FRAME_SAMPLES = 1280 // 80 ms
    }

    private val main = Handler(Looper.getMainLooper())
    private val http = OkHttpClient.Builder().pingInterval(30, TimeUnit.SECONDS).readTimeout(0, TimeUnit.MILLISECONDS).build()
    private var socket: WebSocket? = null
    private var micThread: Thread? = null
    @Volatile private var running = false
    @Volatile private var connected = false
    @Volatile private var expectingWav = false
    /** Muted from the dashboard or by voice: the microphone is fully closed, nothing is sent. */
    @Volatile var muted = false
        private set
    private var backoffMs = 2000L
    private var player: MediaPlayer? = null
    @Volatile var state = "Off"
        private set
    @Volatile var lastReply: String? = null
        private set

    val isConnected get() = connected

    /** Starts or stops to match the settings. Safe to call any time. */
    fun sync() {
        val want = svc.settings.bool("voiceEnabled") && svc.settings.str("voiceUrl").isNotBlank()
        if (want && !running) start() else if (!want && running) stop()
    }

    /** Settings changed while running: reconnect with the new address or token. */
    fun restart() {
        stop()
        sync()
    }

    private fun start() {
        if (ContextCompat.checkSelfPermission(svc, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            state = "Microphone permission not granted"
            return
        }
        running = true
        backoffMs = 2000
        try {
            svc.registerReceiver(powerKey, android.content.IntentFilter().apply {
                addAction(android.content.Intent.ACTION_SCREEN_OFF); addAction(android.content.Intent.ACTION_SCREEN_ON)
            })
        } catch (_: Exception) {}
        connect()
    }

    /** Where the current conversation is: idle, listening, thinking or speaking. */
    @Volatile private var phase = "idle"
    @Volatile private var activeSince = 0L

    /**
     * The power button ends a conversation. Android doesn't tell apps about the button itself,
     * only that the screen went off (or on). Presses while nothing is happening are ignored, and
     * so is the screen coming on by itself when the orb appears.
     */
    private val powerKey = object : android.content.BroadcastReceiver() {
        override fun onReceive(c: android.content.Context, i: android.content.Intent) {
            if (phase == "idle") return
            if (i.action == android.content.Intent.ACTION_SCREEN_ON && android.os.SystemClock.elapsedRealtime() - activeSince < 2500) return
            val ws = socket ?: return
            ws.send(JSONObject().put("type", "stop").toString())
            svc.log("Voice: stopped with the power button")
            stopReply()
        }
    }

    /** Ends what's going on right now: cuts the reply off and lets the orb go. */
    private fun stopReply() {
        main.post {
            expectingWav = false
            player?.let { try { it.stop() } catch (_: Exception) {}; it.release() }
            player = null
            orb("idle")
            state = if (connected) (if (muted) "Muted, microphone off" else "Connected, listening") else state
        }
    }

    fun stop() {
        if (running) try { svc.unregisterReceiver(powerKey) } catch (_: Exception) {}
        running = false
        main.removeCallbacksAndMessages(null)
        socket?.close(1000, "off")
        socket = null
        connected = false
        micThread?.interrupt()
        micThread = null
        player?.release()
        player = null
        state = "Off"
    }

    private fun url(): String {
        var base = svc.settings.str("voiceUrl").trim().trimEnd('/')
        if (!base.startsWith("ws://") && !base.startsWith("wss://")) base = "ws://" + base.removePrefix("http://")
        if (!base.substringAfter("://").contains('/')) base += "/stream"
        val sep = if (base.contains('?')) '&' else '?'
        return base + sep + "token=" + URLEncoder.encode(svc.settings.str("voiceToken"), "UTF-8") +
            "&device=" + URLEncoder.encode(svc.settings.str("cameraName"), "UTF-8")
    }

    private fun connect() {
        if (!running) return
        state = "Connecting…"
        socket = http.newWebSocket(Request.Builder().url(url()).build(), object : WebSocketListener() {
            override fun onOpen(ws: WebSocket, response: Response) {
                connected = true
                backoffMs = 2000
                state = "Connected, listening"
                svc.log("Voice: connected to the NAS")
                ws.send(JSONObject().put("type", "hello").put("device", svc.settings.str("cameraName"))
                    .put("app", "sehracam").put("version", BuildConfigHelper.versionName(svc)).toString())
                // The NAS says {"type":"mute","on":true} right after connecting if it is still muted.
                muted = false
                startMic(ws)
            }

            override fun onMessage(ws: WebSocket, text: String) {
                val o = try { JSONObject(text) } catch (_: Exception) { return }
                when (o.optString("type")) {
                    "wake" -> { tone(ToneGenerator.TONE_PROP_BEEP, 150); state = "Listening to you…"; orb("listening") }
                    "thinking" -> { state = "Thinking…"; orb("thinking") }
                    "idle" -> if (player == null) orb("idle")
                    "stop" -> stopReply()
                    "mute" -> main.post { setMuted(ws, o.optBoolean("on")) }
                    "reply" -> { lastReply = o.optString("text"); expectingWav = true; OrbActivity.caption(o.optString("text"), false) }
                    "heard" -> OrbActivity.caption(o.optString("text"), true)
                    "error" -> { tone(ToneGenerator.TONE_PROP_NACK, 300); state = "Error: ${o.optString("text")}"; orb("idle") }
                }
            }

            override fun onMessage(ws: WebSocket, bytes: ByteString) {
                if (!expectingWav) return
                expectingWav = false
                play(ws, bytes.toByteArray())
            }

            override fun onClosed(ws: WebSocket, code: Int, reason: String) = lost("closed")
            override fun onFailure(ws: WebSocket, t: Throwable, response: Response?) = lost(t.message ?: "failed")
        })
    }

    private fun lost(why: String) {
        if (connected) svc.log("Voice: connection lost ($why)")
        connected = false
        micThread?.interrupt()
        micThread = null
        if (!running) return
        state = "Not connected ($why), retrying"
        main.postDelayed({ connect() }, backoffMs)
        backoffMs = (backoffMs * 2).coerceAtMost(30_000)
    }

    @SuppressLint("MissingPermission")
    private fun startMic(ws: WebSocket) {
        micThread?.interrupt()
        micThread = Thread({
            val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val rec = try {
                AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT, maxOf(min, FRAME_SAMPLES * 2 * 4))
            } catch (e: Exception) {
                state = "Can't open the microphone: ${e.message}"
                return@Thread
            }
            val buf = ByteArray(FRAME_SAMPLES * 2)
            var silentFrames = 0
            try {
                rec.startRecording()
                while (!Thread.currentThread().isInterrupted && connected) {
                    var got = 0
                    while (got < buf.size) {
                        val n = rec.read(buf, got, buf.size - got)
                        if (n <= 0) break
                        got += n
                    }
                    if (got < buf.size) continue
                    // Android can hand an app silence while the camera records sound; tell the user.
                    silentFrames = if (buf.all { it == 0.toByte() }) silentFrames + 1 else 0
                    OrbActivity.micLevel = level(buf, 0, buf.size)
                    if (silentFrames == 125) state = "Microphone gives silence. Try turning off \"Record sound\" in Recording details."
                    ws.send(buf.toByteString())
                }
            } catch (e: Exception) {
                Log.w(TAG, "mic", e)
            } finally {
                try { rec.stop() } catch (_: Exception) {}
                rec.release()
            }
        }, "voice-mic").apply { start() }
    }

    private fun play(ws: WebSocket, wav: ByteArray) {
        main.post {
            state = "Speaking…"
            orb("speaking")
            val f = File(svc.cacheDir, "voice-reply.wav")
            try {
                f.writeBytes(wav)
                OrbActivity.setReplyEnvelope(envelope(wav)) { player?.let { p -> try { p.currentPosition } catch (_: Exception) { -1 } } ?: -1 }
                player?.release()
                player = MediaPlayer().apply {
                    setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                    setDataSource(f.path)
                    setOnCompletionListener { done(ws) }
                    setOnErrorListener { _, _, _ -> done(ws); true }
                    prepare()
                    start()
                }
            } catch (e: Exception) {
                Log.w(TAG, "play", e)
                done(ws)
            }
        }
    }

    private fun done(ws: WebSocket) {
        ws.send(JSONObject().put("type", "played").toString())
        player?.release()
        player = null
        orb("idle")
        state = if (connected) "Connected, listening" else state
    }

    private fun setMuted(ws: WebSocket, on: Boolean) {
        if (on == muted) return
        muted = on
        if (on) {
            micThread?.interrupt()
            micThread = null
            orb("idle")
            state = "Muted, microphone off"
        } else if (connected) {
            startMic(ws)
            state = "Connected, listening"
        }
    }

    /** Loudness of 16-bit PCM, 0 to 1, for the orb animation. */
    private fun level(b: ByteArray, from: Int, to: Int): Float {
        var sum = 0.0; var n = 0; var i = from
        while (i + 1 < to) { val v = ((b[i + 1].toInt() shl 8) or (b[i].toInt() and 0xFF)).toShort().toDouble(); sum += v * v; n++; i += 2 }
        if (n == 0) return 0f
        return (Math.sqrt(sum / n) / 4000.0).coerceIn(0.0, 1.0).toFloat()
    }

    /** Loudness of a WAV reply every 50 ms, so the orb can move with Sehra's voice. */
    private fun envelope(wav: ByteArray): FloatArray {
        if (wav.size < 44) return FloatArray(0)
        val rate = (wav[24].toInt() and 0xFF) or ((wav[25].toInt() and 0xFF) shl 8) or ((wav[26].toInt() and 0xFF) shl 16)
        var off = 12
        while (off + 8 <= wav.size) { // find the "data" chunk
            val id = String(wav, off, 4, Charsets.US_ASCII)
            val len = (wav[off + 4].toInt() and 0xFF) or ((wav[off + 5].toInt() and 0xFF) shl 8) or ((wav[off + 6].toInt() and 0xFF) shl 16) or ((wav[off + 7].toInt() and 0xFF) shl 24)
            if (id == "data") { off += 8; break }
            off += 8 + len
        }
        val step = (if (rate in 8000..96000) rate else 16000) / 20 * 2
        val out = FloatArray(((wav.size - off) / step).coerceAtLeast(0))
        for (k in out.indices) out[k] = level(wav, off + k * step, minOf(wav.size, off + (k + 1) * step))
        return out
    }

    private fun orb(p: String) {
        if (phase == "idle" && p != "idle") activeSince = android.os.SystemClock.elapsedRealtime()
        phase = p
        OrbActivity.update(svc, svc.settings, p)
    }

    private fun tone(type: Int, ms: Int) {
        try {
            val t = ToneGenerator(AudioManager.STREAM_MUSIC, 80)
            t.startTone(type, ms)
            main.postDelayed({ t.release() }, ms + 200L)
        } catch (_: Exception) {
        }
    }
}
