package com.sehra.cam

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings as AndroidSettings
import android.view.View
import android.view.WindowManager
import java.util.Calendar
import kotlin.math.min
import kotlin.math.sin

/**
 * A full screen glowing orb on the phone while Sehra is listening, thinking or speaking.
 * Shown only for the length of one request, on a black screen at low brightness, then the
 * screen goes back off (right away when the app is device owner, otherwise by the phone's own timeout).
 */
class OrbActivity : Activity() {

    companion object {
        @Volatile var phase = "idle"
        /** Loudness of the microphone right now, 0 to 1 (set by the voice client). */
        @Volatile var micLevel = 0f
        @Volatile private var replyEnv = FloatArray(0)
        @Volatile private var replyPos: () -> Int = { -1 }
        @Volatile var heardText = ""
        @Volatile var replyText = ""

        fun setReplyEnvelope(env: FloatArray, position: () -> Int) { replyEnv = env; replyPos = position }

        fun caption(text: String, heard: Boolean) {
            if (heard) { heardText = text; replyText = "" } else replyText = text
        }

        /** How loud the orb should look right now. */
        fun level(): Float = when (phase) {
            "listening" -> micLevel
            "speaking" -> { val ms = replyPos(); val e = replyEnv; if (ms >= 0 && e.isNotEmpty()) e[(ms / 50).coerceIn(0, e.size - 1)] else 0.3f }
            else -> 0f
        }
        private var current: OrbActivity? = null
        private var screenWasOff = false
        private val main = Handler(Looper.getMainLooper())

        /** Called from the voice client whenever the phase changes. */
        fun update(ctx: Context, settings: Settings, newPhase: String) {
            main.post {
                phase = newPhase
                val a = current
                if (newPhase == "idle") { a?.closeSoon(1500); return@post }
                if (a != null) { a.orb.invalidate(); a.cancelClose(); return@post }
                if (newPhase != "listening" || !allowed(ctx, settings)) return@post
                heardText = ""; replyText = ""
                screenWasOff = !ctx.getSystemService(PowerManager::class.java).isInteractive
                try {
                    ctx.startActivity(Intent(ctx, OrbActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS))
                } catch (_: Exception) {
                }
            }
        }

        private fun allowed(ctx: Context, s: Settings) = blockReason(ctx, s) == null

        /** Why the orb would not show right now, in plain words, or null when it will. */
        fun blockReason(ctx: Context, s: Settings): String? {
            if (!s.bool("wakeOrb")) return "switched off in Settings → Voice assistant"
            // Android only lets a background app open a screen when it may draw over other apps
            if (!AndroidSettings.canDrawOverlays(ctx)) return "the phone hasn't given Sehra Cam \"Display over other apps\""
            val from = s.num("orbQuietFrom"); val to = s.num("orbQuietTo")
            if (from == to) return null
            val h = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
            val quiet = if (from < to) h in from until to else h >= from || h < to
            return if (quiet) "quiet hours (%02d:00 to %02d:00 on the phone's clock)".format(from, to) else null
        }
    }

    lateinit var orb: OrbView
    private val closer = Runnable { finishOrb() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        current = this
        if (Build.VERSION.SDK_INT >= 27) { setShowWhenLocked(true); setTurnScreenOn(true) }
        @Suppress("DEPRECATION")
        window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
            WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or WindowManager.LayoutParams.FLAG_FULLSCREEN)
        window.attributes = window.attributes.apply { screenBrightness = 0.35f }
        orb = OrbView(this)
        setContentView(orb)
        @Suppress("DEPRECATION")
        orb.systemUiVisibility = View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
        main.postDelayed(closer, 45_000) // never stay up longer than this
    }

    fun cancelClose() { main.removeCallbacks(closer); main.postDelayed(closer, 45_000) }
    fun closeSoon(ms: Long) { main.removeCallbacks(closer); main.postDelayed(closer, ms) }

    private fun finishOrb() {
        main.removeCallbacks(closer)
        orb.animate().alpha(0f).setDuration(400).withEndAction {
            finish()
            overridePendingTransition(0, 0)
            if (screenWasOff && Updater.isDeviceOwner(this)) {
                try { getSystemService(DevicePolicyManager::class.java).lockNow() } catch (_: Exception) {}
            }
        }.start()
    }

    override fun onDestroy() {
        if (current === this) current = null
        main.removeCallbacks(closer)
        orb.stop()
        super.onDestroy()
    }

    /**
     * A soft, fluid glow on black: four coloured lights drift around each other and blend.
     * Listening: they swell with your voice. Thinking: they swirl inside a ring of dots.
     * Speaking: they move with Sehra's voice. Under it, what Sehra heard and its answer.
     * Capped at 30 frames a second to keep the phone cool.
     */
    class OrbView(ctx: Context) : View(ctx) {
        private val colors = intArrayOf(0xFF00C8BE.toInt(), 0xFF6E28DC.toInt(), 0xFF285AFF.toInt(), 0xFFC83CDC.toInt())
        private val blob = Paint(Paint.ANTI_ALIAS_FLAG).apply { xfermode = android.graphics.PorterDuffXfermode(android.graphics.PorterDuff.Mode.SCREEN) }
        private val label = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x8CFFFFFF.toInt(); textAlign = Paint.Align.CENTER; typeface = android.graphics.Typeface.create("sans-serif-light", android.graphics.Typeface.NORMAL) }
        private val text = android.text.TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xE6FFFFFF.toInt(); typeface = android.graphics.Typeface.create("sans-serif", android.graphics.Typeface.NORMAL) }
        // smoothed look: orbit, speed, size, ring, loudness
        private var orbit = 0.24f; private var speed = 0.6f; private var size = 0.3f; private var ring = 0f; private var lvl = 0f
        private var clock = 0f
        private var last = 0L
        private var alive = true
        private val tick = object : Runnable { override fun run() { if (alive) { invalidate(); postDelayed(this, 33) } } }

        init { setBackgroundColor(Color.BLACK); post(tick) }

        fun stop() { alive = false; removeCallbacks(tick) }

        private fun ease(cur: Float, target: Float, k: Float) = cur + (target - cur) * k

        override fun onDraw(c: Canvas) {
            val now = android.os.SystemClock.uptimeMillis()
            val dt = if (last == 0L) 0.033f else ((now - last) / 1000f).coerceIn(0f, 0.1f)
            last = now
            val p = phase
            val k = (dt * 4f).coerceAtMost(1f)
            val (tO, tS, tZ, tR) = when (p) {
                "listening" -> listOf(0.30f, 1.1f, 1.0f, 0f)
                "thinking" -> listOf(0.42f, 3.2f, 0.55f, 1f)
                "speaking" -> listOf(0.34f, 1.6f, 1.05f, 0f)
                else -> listOf(0.24f, 0.6f, 0.95f, 0f)
            }
            orbit = ease(orbit, tO, k); speed = ease(speed, tS, k); size = ease(size, tZ, k); ring = ease(ring, tR, k)
            lvl = ease(lvl, level(), (dt * 12f).coerceAtMost(1f))
            clock += dt * speed
            val t = clock
            val w = width.toFloat(); val h = height.toFloat()
            val cx = w / 2f; val cy = h * 0.42f
            val base = min(w, h) * 0.26f

            // halo
            blob.shader = RadialGradient(cx, cy, base * 2.4f, 0x385A50FF, 0x00000000, Shader.TileMode.CLAMP)
            c.drawCircle(cx, cy, base * 2.4f, blob)
            for (i in 0 until 4) {
                val a = t * (0.9f + i * 0.23f) + i * (Math.PI.toFloat() / 2f)
                val ox = kotlin.math.cos(a) * base * orbit * (1f + 0.3f * sin(t * 0.7f + i))
                val oy = sin(a * 1.17f) * base * orbit * (1f + 0.3f * kotlin.math.cos(t * 0.5f + i))
                val r = base * size * (0.78f + 0.1f * sin(t * 1.9f + i * 1.7f)) * (1f + lvl * 0.45f)
                val col = colors[i]
                blob.shader = RadialGradient(cx + ox, cy + oy, r, intArrayOf(withAlpha(col, 158), withAlpha(col, 72), withAlpha(col, 0)),
                    floatArrayOf(0f, 0.5f, 1f), Shader.TileMode.CLAMP)
                c.drawCircle(cx + ox, cy + oy, r, blob)
            }
            val cr = base * 0.32f * size * (1f + lvl * 0.5f)
            blob.shader = RadialGradient(cx, cy, cr, 0x47DCEBFF, 0x00FFFFFF, Shader.TileMode.CLAMP)
            c.drawCircle(cx, cy, cr, blob)
            if (ring > 0.05f) {
                val rr = base * 1.25f; val dot = base * 0.08f
                for (j in 0 until 24) {
                    val a = j / 24f * 2f * Math.PI.toFloat() + t * 0.8f
                    val x = cx + kotlin.math.cos(a) * rr; val y = cy + sin(a) * rr
                    val al = ring * (0.25f + 0.75f * ((sin(a - t * 3f) + 1f) / 2f))
                    blob.shader = RadialGradient(x, y, dot, withAlpha(0xFFB4C8FF.toInt(), (al * 255).toInt()), 0, Shader.TileMode.CLAMP)
                    c.drawCircle(x, y, dot, blob)
                }
            }
            blob.shader = null

            // words
            label.textSize = w * 0.04f
            val state = when (p) { "listening" -> "Listening"; "thinking" -> "Thinking"; else -> "" }
            if (state.isNotEmpty()) c.drawText(state, cx, h * 0.68f, label)
            val words = if (p == "speaking" && replyText.isNotBlank()) replyText else if (heardText.isNotBlank()) "\u201C" + heardText + "\u201D" else ""
            if (words.isNotEmpty()) {
                text.textSize = w * 0.05f
                val lay = android.text.StaticLayout.Builder.obtain(words, 0, minOf(words.length, 220), text, (w * 0.84f).toInt())
                    .setAlignment(android.text.Layout.Alignment.ALIGN_CENTER).setMaxLines(4).setEllipsize(android.text.TextUtils.TruncateAt.END).build()
                c.save(); c.translate(w * 0.08f, h * 0.72f); lay.draw(c); c.restore()
            }
        }

        private fun withAlpha(col: Int, a: Int) = (a.coerceIn(0, 255) shl 24) or (col and 0xFFFFFF)
    }
}
