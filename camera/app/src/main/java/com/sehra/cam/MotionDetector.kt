package com.sehra.cam

import android.graphics.Bitmap
import kotlin.math.abs

/**
 * Very light motion detection: shrink each frame to 64x48, compare brightness with the
 * previous one and report what fraction of the picture changed. Cheap enough to run
 * several times a second on the phone, so the NAS does no video analysis at all.
 */
class MotionDetector {
    private val w = 64
    private val h = 48
    private var prev: IntArray? = null
    private var hits = 0

    /** Last measured fraction of changed pixels, 0..1. */
    @Volatile var lastScore = 0f
        private set

    fun reset() {
        prev = null
        hits = 0
    }

    /** Returns true when motion was seen in two checks in a row. */
    fun check(frame: Bitmap, sensitivity: Int): Boolean {
        val small = Bitmap.createScaledBitmap(frame, w, h, true)
        val px = IntArray(w * h)
        small.getPixels(px, 0, w, 0, 0, w, h)
        if (small !== frame) small.recycle()
        val luma = IntArray(px.size) { i ->
            val c = px[i]
            ((c shr 16 and 0xff) * 3 + (c shr 8 and 0xff) * 6 + (c and 0xff)) / 10
        }
        val p = prev
        prev = luma
        if (p == null) return false
        var changed = 0
        for (i in luma.indices) if (abs(luma[i] - p[i]) > 22) changed++
        val score = changed.toFloat() / luma.size
        lastScore = score
        val threshold = THRESHOLDS[(sensitivity - 1).coerceIn(0, THRESHOLDS.size - 1)]
        hits = if (score >= threshold) hits + 1 else 0
        return hits >= 2
    }

    companion object {
        // Sensitivity 1 (needs a big change) .. 10 (reacts to small changes)
        private val THRESHOLDS = floatArrayOf(0.25f, 0.18f, 0.12f, 0.08f, 0.05f, 0.035f, 0.025f, 0.018f, 0.012f, 0.008f)
    }
}
