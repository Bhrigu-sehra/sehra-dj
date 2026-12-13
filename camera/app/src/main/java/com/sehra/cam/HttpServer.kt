package com.sehra.cam

import android.util.Base64
import android.util.Log
import java.io.BufferedInputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.net.URLDecoder
import java.util.concurrent.Executors

/** A tiny HTTP/1.1 server: enough for the dashboard, the MJPEG stream and file downloads. */
class HttpServer(private val port: Int, private val handler: (Request, Response) -> Unit) {

    class Request(
        val method: String,
        val path: String,
        val query: Map<String, String>,
        val headers: Map<String, String>,
        val body: ByteArray,
        val socket: Socket,
    ) {
        val bodyText: String get() = String(body, Charsets.UTF_8)
    }

    class Response(val out: OutputStream) {
        var sent = false
            private set

        fun headers(code: Int, type: String, length: Long? = null, extra: Map<String, String> = emptyMap()) {
            val sb = StringBuilder()
            sb.append("HTTP/1.1 ").append(code).append(' ').append(reason(code)).append("\r\n")
            sb.append("Content-Type: ").append(type).append("\r\n")
            if (length != null) sb.append("Content-Length: ").append(length).append("\r\n")
            sb.append("Cache-Control: no-store\r\n")
            sb.append("Access-Control-Allow-Origin: *\r\n")
            sb.append("Connection: close\r\n")
            for ((k, v) in extra) sb.append(k).append(": ").append(v).append("\r\n")
            sb.append("\r\n")
            out.write(sb.toString().toByteArray())
            sent = true
        }

        fun send(code: Int, type: String, body: ByteArray, extra: Map<String, String> = emptyMap()) {
            headers(code, type, body.size.toLong(), extra)
            out.write(body)
            out.flush()
        }

        fun text(code: Int, body: String, type: String = "text/plain; charset=utf-8") =
            send(code, type, body.toByteArray())

        fun json(body: String, code: Int = 200) = text(code, body, "application/json; charset=utf-8")

        /** Sends a file, honouring a single "Range: bytes=a-b" so browsers can seek in videos. */
        fun file(f: File, type: String, range: String?, download: Boolean) {
            val total = f.length()
            var start = 0L
            var end = total - 1
            var code = 200
            val m = range?.let { Regex("bytes=(\\d*)-(\\d*)").find(it) }
            if (m != null && total > 0) {
                val (a, b) = m.destructured
                if (a.isNotEmpty()) {
                    start = a.toLong()
                    if (b.isNotEmpty()) end = minOf(b.toLong(), total - 1)
                } else if (b.isNotEmpty()) {
                    start = maxOf(0, total - b.toLong())
                }
                code = 206
            }
            val extra = mutableMapOf("Accept-Ranges" to "bytes")
            if (code == 206) extra["Content-Range"] = "bytes $start-$end/$total"
            if (download) extra["Content-Disposition"] = "attachment; filename=\"${f.name}\""
            val len = (end - start + 1).coerceAtLeast(0)
            headers(code, type, len, extra)
            f.inputStream().use { ins ->
                ins.skip(start)
                val buf = ByteArray(64 * 1024)
                var left = len
                while (left > 0) {
                    val n = ins.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
                    if (n < 0) break
                    out.write(buf, 0, n)
                    left -= n
                }
            }
            out.flush()
        }

        private fun reason(code: Int) = when (code) {
            200 -> "OK"; 206 -> "Partial Content"; 204 -> "No Content"; 400 -> "Bad Request"
            401 -> "Unauthorized"; 404 -> "Not Found"; 500 -> "Internal Server Error"; else -> "OK"
        }
    }

    private var server: ServerSocket? = null
    private val pool = Executors.newCachedThreadPool()
    @Volatile private var running = false

    fun start() {
        if (running) return
        running = true
        Thread({
            while (running) {
                try {
                    val ss = ServerSocket(port)
                    ss.reuseAddress = true
                    server = ss
                    while (running) {
                        val s = ss.accept()
                        pool.execute { handle(s) }
                    }
                } catch (e: Exception) {
                    if (running) {
                        Log.w(TAG, "server error, retrying", e)
                        Thread.sleep(2000)
                    }
                } finally {
                    try { server?.close() } catch (_: Exception) {}
                }
            }
        }, "http-accept").start()
    }

    fun stop() {
        running = false
        try { server?.close() } catch (_: Exception) {}
    }

    private fun handle(s: Socket) {
        s.use { sock ->
            try {
                sock.soTimeout = 15000
                sock.tcpNoDelay = true
                val ins = BufferedInputStream(sock.getInputStream())
                val requestLine = readLine(ins) ?: return
                val parts = requestLine.split(" ")
                if (parts.size < 2) return
                val headers = mutableMapOf<String, String>()
                while (true) {
                    val line = readLine(ins) ?: break
                    if (line.isEmpty()) break
                    val i = line.indexOf(':')
                    if (i > 0) headers[line.substring(0, i).trim().lowercase()] = line.substring(i + 1).trim()
                }
                val len = headers["content-length"]?.toIntOrNull()?.coerceIn(0, 1_000_000) ?: 0
                val body = ByteArray(len)
                var read = 0
                while (read < len) {
                    val n = ins.read(body, read, len - read)
                    if (n < 0) break
                    read += n
                }
                val target = parts[1]
                val q = target.indexOf('?')
                val path = URLDecoder.decode(if (q >= 0) target.substring(0, q) else target, "UTF-8")
                val query = if (q >= 0) parseQuery(target.substring(q + 1)) else emptyMap()
                val req = Request(parts[0].uppercase(), path, query, headers, body, sock)
                val res = Response(sock.getOutputStream())
                handler(req, res)
                if (!res.sent) res.text(404, "Not found")
            } catch (_: SocketException) {
            } catch (e: Exception) {
                Log.w(TAG, "request failed", e)
            }
        }
    }

    private fun readLine(ins: InputStream): String? {
        val sb = StringBuilder()
        while (true) {
            val c = ins.read()
            if (c < 0) return if (sb.isEmpty()) null else sb.toString()
            if (c == '\n'.code) return sb.toString().trimEnd('\r')
            sb.append(c.toChar())
            if (sb.length > 8192) return null
        }
    }

    companion object {
        private const val TAG = "HttpServer"

        fun parseQuery(q: String): Map<String, String> = q.split("&").filter { it.isNotEmpty() }.associate {
            val i = it.indexOf('=')
            if (i < 0) URLDecoder.decode(it, "UTF-8") to ""
            else URLDecoder.decode(it.substring(0, i), "UTF-8") to URLDecoder.decode(it.substring(i + 1), "UTF-8")
        }

        /** Checks HTTP Basic auth (any user name, the dashboard password) or ?key=password. */
        fun authorized(req: Request, password: String): Boolean {
            if (password.isEmpty()) return true
            if (req.query["key"] == password) return true
            val h = req.headers["authorization"] ?: return false
            if (!h.startsWith("Basic ", ignoreCase = true)) return false
            return try {
                val decoded = String(Base64.decode(h.substring(6).trim(), Base64.DEFAULT))
                decoded.substringAfter(':') == password
            } catch (_: Exception) {
                false
            }
        }
    }
}
