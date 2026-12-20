package com.sehra.cam

import android.animation.ValueAnimator
import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.graphics.SweepGradient
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings as AndroidSettings
import android.view.View
import android.view.WindowManager
import android.view.animation.LinearInterpolator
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

    /** Draws the orb. Listening: breathing pulse. Thinking: spinning ring. Speaking: ripples. */
    class OrbView(ctx: Context) : View(ctx) {
        private val core = Paint(Paint.ANTI_ALIAS_FLAG)
        private val glow = Paint(Paint.ANTI_ALIAS_FLAG)
        private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
        private var t = 0f
        private val anim = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 1000; repeatCount = ValueAnimator.INFINITE; interpolator = LinearInterpolator()
            addUpdateListener { t += 1f / 60f; invalidate() }
            start()
        }

        init { setBackgroundColor(Color.BLACK) }

        fun stop() = anim.cancel()

        override fun onDraw(c: Canvas) {
            val cx = width / 2f; val cy = height / 2f
            val base = min(width, height) * 0.22f
            val p = phase
            val (inner, outer) = when (p) {
                "thinking" -> 0xFFF5A524.toInt() to 0xFF4F6BFF.toInt()
                "speaking" -> 0xFFE4C6FF.toInt() to 0xFFC77DFF.toInt()
                else -> 0xFF9FB6FF.toInt() to 0xFF4F6BFF.toInt()
            }
            val scale = when (p) {
                "listening" -> 1f + 0.10f * sin(t * 7f)
                "speaking" -> 1f + 0.06f * sin(t * 4f)
                else -> 1f
            }
            val r = base * scale
            glow.shader = RadialGradient(cx, cy, r * 1.8f, intArrayOf(outer and 0x66FFFFFF, Color.TRANSPARENT), null, Shader.TileMode.CLAMP)
            c.drawCircle(cx, cy, r * 1.8f, glow)
            if (p == "speaking") {
                for (i in 0 until 3) {
                    val k = ((t * 0.55f) + i / 3f) % 1f
                    ring.strokeWidth = base * 0.04f
                    ring.color = outer
                    ring.alpha = ((1f - k) * 200).toInt()
                    c.drawCircle(cx, cy, r * (1f + k * 0.9f), ring)
                }
            }
            if (p == "thinking") {
                c.save()
                c.rotate(t * 330f, cx, cy)
                ring.shader = SweepGradient(cx, cy, intArrayOf(inner, outer, 0xFFC77DFF.toInt(), inner), null)
                ring.strokeWidth = base * 0.16f
                ring.alpha = 255
                c.drawCircle(cx, cy, r * 0.92f, ring)
                ring.shader = null
                c.restore()
                core.shader = RadialGradient(cx - r * 0.3f, cy - r * 0.3f, r, 0xFF2B3560.toInt(), 0xFF141A33.toInt(), Shader.TileMode.CLAMP)
                c.drawCircle(cx, cy, r * 0.82f, core)
            } else {
                core.shader = RadialGradient(cx - r * 0.3f, cy - r * 0.3f, r * 1.3f, intArrayOf(inner, outer, 0xFF2A1650.toInt()), floatArrayOf(0f, 0.45f, 1f), Shader.TileMode.CLAMP)
                c.drawCircle(cx, cy, r, core)
            }
        }
    }
}
