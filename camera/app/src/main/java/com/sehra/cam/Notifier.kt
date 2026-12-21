package com.sehra.cam

import android.util.Base64
import android.util.Log
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Sends events to an automation webhook (n8n on the NAS), which turns them into WhatsApp messages
 * or smart plug switches: motion alerts in secure mode, and battery full / low for the charging loop.
 */
class Notifier(private val svc: CameraService) {

    private val exec = Executors.newSingleThreadExecutor()
    private val time = SimpleDateFormat("d MMM, HH:mm:ss", Locale.US)
    @Volatile private var lastMotionAlert = 0L
    @Volatile var lastResult: String = "Nothing sent yet"
        private set

    // Charging loop state, so each event is sent once per cycle.
    private var sentFull = false
    private var sentLow = false

    fun shutdown() = exec.shutdownNow()

    private val url get() = svc.settings.str("webhookUrl")

    /** Called when motion starts. Sends at most one alert per cooldown period. */
    fun motion(score: Float) {
        if (!svc.settings.bool("secureMode") || url.isBlank()) return
        val now = System.currentTimeMillis()
        if (now - lastMotionAlert < svc.settings.num("alertCooldownSeconds") * 1000L) return
        lastMotionAlert = now
        exec.execute {
            val o = base("motion")
                .put("text", "🚨 Motion on ${svc.settings.str("cameraName")} at ${time.format(Date())}")
                .put("motionPercent", Math.round(score * 100))
            snapshot()?.let { o.put("snapshot", Base64.encodeToString(it, Base64.NO_WRAP)).put("snapshotMime", "image/jpeg") }
            post(o)
        }
    }

    /** Checked every 20 seconds with the battery level, for the smart plug charging loop. */
    fun battery(level: Int, charging: Boolean) {
        if (url.isBlank()) return
        val stop = svc.settings.num("chargeStopAt")
        val start = svc.settings.num("chargeStartAt")
        if (level >= stop && charging && !sentFull) {
            sentFull = true
            sentLow = false
            exec.execute { post(base("battery_full").put("text", "🔋 ${svc.settings.str("cameraName")} is at $level%. Switch the charger off.")) }
        } else if (level <= start && !charging && !sentLow) {
            sentLow = true
            sentFull = false
            exec.execute { post(base("battery_low").put("text", "🪫 ${svc.settings.str("cameraName")} is down to $level%. Switch the charger on.")) }
        }
        if (level in (start + 1) until stop) {
            // In the middle: allow the next event at either end.
            if (charging) sentLow = false else sentFull = false
        }
    }

    /** Something is wrong with the camera itself: tell the user on WhatsApp. */
    fun problem(text: String) {
        if (url.isBlank()) return
        exec.execute { post(base("camera_problem").put("text", text)) }
    }

    /** Test button on the dashboard. Returns null on success or an error. */
    fun test(): String? {
        if (url.isBlank()) return "Fill in the webhook address first."
        val o = base("test").put("text", "✅ ${svc.settings.str("cameraName")} can reach your automations.")
        snapshot()?.let { o.put("snapshot", Base64.encodeToString(it, Base64.NO_WRAP)).put("snapshotMime", "image/jpeg") }
        return post(o)
    }

    private fun base(event: String): JSONObject {
        val st = svc.status()
        return JSONObject()
            .put("event", event)
            .put("camera", svc.settings.str("cameraName"))
            .put("time", System.currentTimeMillis())
            .put("battery", st.optInt("battery"))
            .put("charging", st.optBoolean("charging"))
            .put("temperature", st.optDouble("temperature"))
            .put("dashboard", st.optJSONArray("addresses")?.optString(0)?.let { "http://$it:${CameraService.PORT}" } ?: "")
    }

    /** A fresh picture with the name and time on it. Asks the camera for one if nobody is watching. */
    private fun snapshot(): ByteArray? {
        val ch = FrameHub.stamped
        val fresh = FrameHub.stampedWanted()
        ch.lastWanted = System.currentTimeMillis()
        val cur = ch.current()
        return ((if (fresh) cur else null) ?: ch.waitNext(cur?.first ?: -1, 4000))?.second
    }

    private fun post(o: JSONObject): String? {
        return try {
            val c = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = 8000
                readTimeout = 15000
                setRequestProperty("Content-Type", "application/json")
            }
            c.outputStream.use { it.write(o.toString().toByteArray()) }
            val code = c.responseCode
            lastResult = "${o.optString("event")}: HTTP $code at ${time.format(Date())}"
            if (code in 200..299) null else "The webhook answered HTTP $code."
        } catch (e: Exception) {
            Log.w("Notifier", "webhook failed", e)
            lastResult = "${o.optString("event")}: failed (${e.message})"
            "Couldn't reach the webhook: ${e.message}"
        }
    }
}
