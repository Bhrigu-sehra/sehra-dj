package com.sehra.cam

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.SocketException

/** Routes for the PC dashboard, the live stream and the recordings on the phone. */
class Dashboard(private val svc: CameraService) {

    private val page: ByteArray by lazy { svc.assets.open("index.html").use { it.readBytes() } }

    fun handle(req: HttpServer.Request, res: HttpServer.Response) {
        if (!HttpServer.authorized(req, svc.settings.str("webPassword"))) {
            res.send(401, "text/plain", "Password needed".toByteArray(), mapOf("WWW-Authenticate" to "Basic realm=\"Sehra Cam\""))
            return
        }
        when {
            req.path == "/" || req.path == "/index.html" -> res.send(200, "text/html; charset=utf-8", page)
            req.path == "/stream.mjpeg" || req.path == "/video" || req.path == "/mjpeg" -> stream(res)
            req.path == "/snapshot.jpg" || req.path == "/shot.jpg" -> snapshot(req, res)
            req.path == "/api/status" -> res.json(svc.status().toString())
            req.path == "/api/settings" && req.method == "GET" -> res.json(svc.settings.toJson().toString())
            req.path == "/api/settings" && req.method == "POST" -> saveSettings(req, res)
            req.path == "/api/action" -> action(req, res)
            req.path == "/api/recordings" -> recordings(res)
            req.path.startsWith("/recordings/") -> recordingFile(req, res)
            else -> res.text(404, "Not found")
        }
    }

    private fun stream(res: HttpServer.Response) {
        val boundary = "sehracamframe"
        res.headers(200, "multipart/x-mixed-replace; boundary=$boundary")
        FrameHub.streamClients++
        try {
            var seq = -1L
            while (true) {
                val next = FrameHub.waitNext(seq, 5000) ?: continue
                seq = next.first
                val jpeg = next.second
                res.out.write("--$boundary\r\nContent-Type: image/jpeg\r\nContent-Length: ${jpeg.size}\r\n\r\n".toByteArray())
                res.out.write(jpeg)
                res.out.write("\r\n".toByteArray())
                res.out.flush()
            }
        } catch (_: SocketException) {
        } catch (_: java.io.IOException) {
        } finally {
            FrameHub.streamClients--
        }
    }

    private fun snapshot(req: HttpServer.Request, res: HttpServer.Response) {
        val frame = FrameHub.current() ?: FrameHub.waitNext(-1, 3000)
        if (frame == null) {
            res.text(503, "No picture yet, the camera is off or starting.")
            return
        }
        val extra = if (req.query.containsKey("download"))
            mapOf("Content-Disposition" to "attachment; filename=\"snapshot.jpg\"") else emptyMap()
        res.send(200, "image/jpeg", frame.second, extra)
    }

    private fun saveSettings(req: HttpServer.Request, res: HttpServer.Response) {
        val changed = svc.settings.update(JSONObject(req.bodyText))
        svc.settingsChanged(changed)
        if (changed.isNotEmpty()) svc.log("Settings changed: ${changed.joinToString()}")
        res.json(JSONObject().put("ok", true).put("changed", JSONArray(changed.toList())).toString())
    }

    private fun action(req: HttpServer.Request, res: HttpServer.Response) {
        val o = JSONObject().put("ok", true)
        when (req.query["do"]) {
            "switch" -> o.put("lens", svc.switchLens())
            "torch" -> o.put("ok", svc.setTorch(req.query["on"] == "1"))
            "pause" -> svc.setPaused(true)
            "resume" -> svc.setPaused(false)
            "record" -> svc.recordNow(req.query["minutes"]?.toIntOrNull() ?: 5)
            "stoprecord" -> svc.recordNow(0)
            "mode" -> {
                svc.settings.set("recordMode", req.query["mode"] ?: "motion")
                svc.log("Recording mode: ${svc.settings.str("recordMode")}")
            }
            "testnas" -> {
                val err = svc.uploader.test()
                o.put("ok", err == null).put("message", err ?: "It works. Sehra Cam can save to the NAS.")
            }
            "uploadnow" -> svc.uploader.kick()
            "restart" -> svc.bindCamera()
            else -> o.put("ok", false).put("message", "Unknown action")
        }
        res.json(o.toString())
    }

    private fun recordings(res: HttpServer.Response) {
        val arr = JSONArray()
        svc.recordingsDir.listFiles { f -> f.name.endsWith(".mp4") }?.sortedByDescending { it.name }?.forEach {
            arr.put(
                JSONObject()
                    .put("name", it.name)
                    .put("bytes", it.length())
                    .put("modified", it.lastModified())
                    .put("onNas", File(it.path + ".uploaded").exists()),
            )
        }
        res.json(arr.toString())
    }

    private fun recordingFile(req: HttpServer.Request, res: HttpServer.Response) {
        val name = req.path.removePrefix("/recordings/")
        if (name.contains('/') || name.contains("..") || !name.endsWith(".mp4")) {
            res.text(400, "Bad name")
            return
        }
        val f = File(svc.recordingsDir, name)
        if (!f.exists()) {
            res.text(404, "Not found")
            return
        }
        if (req.method == "DELETE" || req.query["delete"] == "1") {
            f.delete()
            File(f.path + ".uploaded").delete()
            res.json("{\"ok\":true}")
            return
        }
        res.file(f, "video/mp4", req.headers["range"], req.query.containsKey("download"))
    }
}
