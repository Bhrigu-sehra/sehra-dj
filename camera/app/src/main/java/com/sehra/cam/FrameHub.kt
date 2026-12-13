package com.sehra.cam

/** Holds the newest JPEG frame and lets stream readers wait for the next one. */
object FrameHub {
    private val lock = Object()
    private var latest: ByteArray? = null
    private var seq = 0L

    @Volatile var streamClients = 0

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
