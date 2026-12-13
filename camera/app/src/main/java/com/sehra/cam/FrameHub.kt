package com.sehra.cam

/** Newest JPEG frame for one kind of picture, with waiting for the next one. */
class FrameChannel {
    private val lock = Object()
    private var latest: ByteArray? = null
    private var seq = 0L

    @Volatile var clients = 0
    @Volatile var lastWanted = 0L

    fun publish(jpeg: ByteArray) {
        synchronized(lock) {
            latest = jpeg
            seq++
            lock.notifyAll()
        }
    }

    fun current(): Pair<Long, ByteArray>? = synchronized(lock) { latest?.let { seq to it } }

    /** Blocks until a frame newer than [lastSeq] arrives, or returns null after [timeoutMs]. */
    fun waitNext(lastSeq: Long, timeoutMs: Long): Pair<Long, ByteArray>? {
        synchronized(lock) {
            val end = System.currentTimeMillis() + timeoutMs
            while (seq == lastSeq || latest == null) {
                val left = end - System.currentTimeMillis()
                if (left <= 0) return null
                lock.wait(left)
            }
            return seq to latest!!
        }
    }

    fun clear() = synchronized(lock) { latest = null }
}

object FrameHub {
    /** The normal picture, with the camera name and time on it (if turned on). */
    val stamped = FrameChannel()
    /** A clean picture with nothing drawn on it, for webcam use (Meet, OBS). */
    val clean = FrameChannel()

    /** Someone is watching the clean feed now, or asked for a clean snapshot in the last few seconds. */
    fun cleanWanted(): Boolean = clean.clients > 0 || System.currentTimeMillis() - clean.lastWanted < 5000

    /** Someone is looking at the normal picture: a stream, a recent snapshot, or the app screen. */
    fun stampedWanted(): Boolean = stamped.clients > 0 || System.currentTimeMillis() - stamped.lastWanted < 5000

    fun channel(cleanFeed: Boolean) = if (cleanFeed) clean else stamped

    val totalClients: Int get() = stamped.clients + clean.clients

    fun clear() {
        stamped.clear()
        clean.clear()
    }
}
