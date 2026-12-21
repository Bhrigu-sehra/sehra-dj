package com.sehra.cam

import android.content.Context
import org.json.JSONObject

/**
 * Everything the user can change from the PC dashboard. Stored in SharedPreferences.
 * Each field has a key, a default and a type so the dashboard can read and write them as JSON.
 */
class Settings(context: Context) {
    private val prefs = context.getSharedPreferences("sehracam", Context.MODE_PRIVATE)

    sealed class Field(val key: String) {
        class Str(key: String, val def: String, val secret: Boolean = false) : Field(key)
        class Num(key: String, val def: Int, val min: Int, val max: Int) : Field(key)
        class Bool(key: String, val def: Boolean) : Field(key)
    }

    companion object {
        val FIELDS = listOf(
            Field.Str("cameraName", "Camera 1"),
            Field.Str("lens", "back"),                 // back | front
            Field.Str("orientation", "auto"),          // auto | 0 | 90 | 180 | 270
            Field.Num("streamWidth", 1280, 320, 1920),
            Field.Num("streamFps", 12, 1, 30),
            Field.Num("jpegQuality", 70, 30, 95),
            Field.Num("webcamFps", 25, 5, 30),
            Field.Str("recordMode", "motion"),         // off | continuous | motion
            Field.Str("videoQuality", "FHD"),          // SD | HD | FHD
            Field.Num("videoBitrateMbps", 4, 1, 20),   // lower = smaller files
            Field.Bool("recordAudio", true),
            Field.Num("segmentMinutes", 5, 1, 60),
            Field.Num("motionSensitivity", 5, 1, 10),
            Field.Num("motionHoldSeconds", 20, 5, 300),
            Field.Bool("timestamp", true),
            Field.Bool("nasEnabled", false),
            Field.Str("nasHost", ""),
            Field.Str("nasShare", ""),
            Field.Str("nasFolder", "Cameras"),
            Field.Str("nasUser", ""),
            Field.Str("nasPassword", "", secret = true),
            Field.Str("nasDomain", ""),
            Field.Bool("keepAfterUpload", false),
            Field.Num("phoneStorageGb", 4, 1, 64),
            Field.Bool("autoStart", true),
            Field.Bool("autoUpdate", true),
            Field.Str("webhookUrl", ""),               // n8n webhook for alerts and battery events
            Field.Bool("secureMode", false),           // send a motion alert every time
            Field.Num("alertCooldownSeconds", 60, 10, 3600),
            Field.Num("chargeStopAt", 100, 50, 100),   // ask n8n to switch the plug off here
            Field.Num("chargeStartAt", 40, 10, 90),    // and back on here
            Field.Bool("voiceEnabled", false),         // optional voice module, off to save power
            Field.Str("voiceUrl", ""),                 // ws://<nas>:8765/stream
            Field.Str("voiceToken", "", secret = true),
            Field.Bool("wakeOrb", true),               // light the phone screen with an orb on the wake word
            Field.Num("orbQuietFrom", 23, 0, 23),      // no orb between these hours (same number = never quiet)
            Field.Num("orbQuietTo", 7, 0, 23),
        )
        private val byKey = FIELDS.associateBy { it.key }
        const val SECRET_PLACEHOLDER = "********"
    }

    fun str(key: String): String {
        val f = byKey[key] as Field.Str
        return prefs.getString(key, f.def) ?: f.def
    }

    fun num(key: String): Int {
        val f = byKey[key] as Field.Num
        return prefs.getInt(key, f.def)
    }

    fun bool(key: String): Boolean {
        val f = byKey[key] as Field.Bool
        return prefs.getBoolean(key, f.def)
    }

    fun set(key: String, value: Any) {
        val e = prefs.edit()
        when (val f = byKey[key]) {
            is Field.Str -> e.putString(key, value.toString().trim())
            is Field.Num -> e.putInt(key, value.toString().toDouble().toInt().coerceIn(f.min, f.max))
            is Field.Bool -> e.putBoolean(key, value == true || value.toString() == "true")
            null -> return
        }
        e.apply()
    }

    /** Settings as JSON for the dashboard. Passwords are never sent back, only whether one is set. */
    fun toJson(): JSONObject {
        val o = JSONObject()
        for (f in FIELDS) {
            when (f) {
                is Field.Str -> {
                    val v = str(f.key)
                    o.put(f.key, if (f.secret) (if (v.isEmpty()) "" else SECRET_PLACEHOLDER) else v)
                }
                is Field.Num -> o.put(f.key, num(f.key))
                is Field.Bool -> o.put(f.key, bool(f.key))
            }
        }
        return o
    }

    /** Applies changed values from the dashboard. Returns the keys that actually changed. */
    fun update(json: JSONObject): Set<String> {
        val changed = mutableSetOf<String>()
        for (f in FIELDS) {
            if (!json.has(f.key)) continue
            val v = json.get(f.key)
            if (f is Field.Str && f.secret && v.toString() == SECRET_PLACEHOLDER) continue
            val before = toJsonValue(f)
            set(f.key, v)
            if (toJsonValue(f) != before) changed += f.key
        }
        return changed
    }

    private fun toJsonValue(f: Field): Any = when (f) {
        is Field.Str -> str(f.key)
        is Field.Num -> num(f.key)
        is Field.Bool -> bool(f.key)
    }
}
