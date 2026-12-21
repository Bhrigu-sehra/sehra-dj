package com.sehra.cam

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.SocketException

/** Routes for the PC dashboard, the live stream and the recordings on the phone. */
class Dashboard(private val svc: CameraService) {

    private val page: ByteArray by lazy { svc.assets.open("index.html").use { it.readBytes() } }
    private val webcamPage: ByteArray by lazy { svc.assets.open("webcam.html").use { it.readBytes() } }

    fun handle(req: HttpServer.Request, res: HttpServer.Response) {
        val auth = svc.auth
        // Open to everyone: the page itself (it holds no data) and the login endpoints.
        when (req.path) {
            "/", "/index.html" -> return res.send(200, "text/html; charset=utf-8", page)
            "/api/session" -> return res.json(
                JSONObject().put("setup", !auth.isSetUp).put("loggedIn", auth.allowed(req))
                    .put("user", if (auth.allowed(req)) auth.user else "").toString(),
            )
            "/api/setup" -> return setup(req, res)
            "/api/login" -> return login(req, res)
            "/api/logout" -> {
                auth.logout(auth.cookie(req, Auth.COOKIE))
                return res.send(200, "application/json", "{\"ok\":true}".toByteArray(), mapOf("Set-Cookie" to clearCookie()))
            }
        }
        if (!auth.allowed(req)) {
            val extra = if (req.path.startsWith("/api/")) emptyMap() else mapOf("WWW-Authenticate" to "Basic realm=\"Sehra Cam\"")
            res.send(401, "application/json", "{\"error\":\"login\"}".toByteArray(), extra)
            return
        }
        when {
            req.path == "/stream.mjpeg" || req.path == "/video" || req.path == "/mjpeg" -> stream(req, res)
            req.path == "/webcam" -> res.send(200, "text/html; charset=utf-8", webcamPage)
            req.path == "/api/recordings/delete" && req.method == "POST" -> bulkDelete(req, res)
            req.path == "/api/peers" && req.method == "GET" -> res.json(JSONObject().put("cameras", svc.peers.list()).put("found", svc.peers.discoveredJson()).toString())
            req.path == "/api/peers" && req.method == "POST" -> addPeer(req, res)
            req.path.startsWith("/api/peers/") -> peerRequest(req, res)
            req.path == "/snapshot.jpg" || req.path == "/shot.jpg" -> snapshot(req, res)
            req.path == "/api/status" -> res.json(svc.status().toString())
            req.path == "/api/voice" -> res.json(voiceInfo().toString())
            req.path == "/api/summary" -> res.json(JSONObject().put("text", svc.summary()).toString())
            req.path == "/api/apikey" && req.method == "GET" -> res.json(JSONObject().put("apiKey", svc.auth.apiKey).toString())
            req.path == "/api/apikey" && req.method == "POST" -> res.json(JSONObject().put("apiKey", svc.auth.newApiKey()).toString())
            req.path == "/api/settings" && req.method == "GET" -> res.json(svc.settings.toJson().put("loginUser", auth.user).toString())
            req.path == "/api/settings" && req.method == "POST" -> saveSettings(req, res)
            req.path == "/api/password" && req.method == "POST" -> changePassword(req, res)
            req.path == "/api/action" -> action(req, res)
            req.path == "/api/recordings" -> recordings(res)
            req.path.startsWith("/recordings/") -> recordingFile(req, res)
            else -> res.text(404, "Not found")
        }
    }

    private fun sessionCookie(token: String) =
        "${Auth.COOKIE}=$token; Path=/; Max-Age=${Auth.MAX_AGE_SECONDS}; HttpOnly; SameSite=Lax"

    private fun clearCookie() = "${Auth.COOKIE}=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax"

    private fun body(req: HttpServer.Request): JSONObject = try { JSONObject(req.bodyText) } catch (_: Exception) { JSONObject() }

    private fun validNew(user: String, password: String): String? = when {
        user.isBlank() -> "Pick a user name."
        password.length < 6 -> "Use at least 6 characters for the password."
        else -> null
    }

    private fun setup(req: HttpServer.Request, res: HttpServer.Response) {
        if (svc.auth.isSetUp) return res.json("{\"ok\":false,\"message\":\"A login is already set.\"}", 403)
        val b = body(req)
        val user = b.optString("user").trim()
        val pass = b.optString("password")
        validNew(user, pass)?.let { return res.json(JSONObject().put("ok", false).put("message", it).toString(), 400) }
        svc.auth.setCredentials(user, pass)
        b.optString("cameraName").trim().takeIf { it.isNotEmpty() }?.let {
            svc.settings.set("cameraName", it)
            svc.settingsChanged(setOf("cameraName"))
        }
        svc.log("Dashboard login created for $user")
        val token = svc.auth.login(user, pass)!!
        res.send(200, "application/json", "{\"ok\":true}".toByteArray(), mapOf("Set-Cookie" to sessionCookie(token)))
    }

    private fun login(req: HttpServer.Request, res: HttpServer.Response) {
        val b = body(req)
        val token = svc.auth.login(b.optString("user"), b.optString("password"))
        if (token == null) {
            val msg = if (svc.auth.lockedOut) "Too many wrong tries. Wait 5 minutes and try again." else "Wrong user name or password."
            svc.log("Failed dashboard login from ${req.socket.inetAddress.hostAddress}")
            return res.json(JSONObject().put("ok", false).put("message", msg).toString(), 401)
        }
        res.send(200, "application/json", "{\"ok\":true}".toByteArray(), mapOf("Set-Cookie" to sessionCookie(token)))
    }

    private fun changePassword(req: HttpServer.Request, res: HttpServer.Response) {
        val b = body(req)
        if (!svc.auth.checkPassword(b.optString("current")))
            return res.json("{\"ok\":false,\"message\":\"The current password is wrong.\"}", 400)
        val user = b.optString("user").trim().ifEmpty { svc.auth.user }
        val pass = b.optString("password")
        validNew(user, pass)?.let { return res.json(JSONObject().put("ok", false).put("message", it).toString(), 400) }
        svc.auth.setCredentials(user, pass)
        svc.log("Dashboard login changed")
        val token = svc.auth.login(user, pass)!!
        res.send(200, "application/json", "{\"ok\":true}".toByteArray(), mapOf("Set-Cookie" to sessionCookie(token)))
    }

    private fun stream(req: HttpServer.Request, res: HttpServer.Response) {
        val ch = FrameHub.channel(req.query["clean"] == "1")
        val boundary = "sehracamframe"
        res.headers(200, "multipart/x-mixed-replace; boundary=$boundary")
        ch.clients++
        try {
            var seq = -1L
            var idle = 0
            while (true) {
                val next = ch.waitNext(seq, 5000)
                if (next == null) {
                    if (++idle > 60) break // nothing for 5 minutes, let the viewer reconnect
                    continue
                }
                idle = 0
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
            ch.clients--
        }
    }

    private fun snapshot(req: HttpServer.Request, res: HttpServer.Response) {
        val clean = req.query["clean"] == "1"
        val ch = FrameHub.channel(clean)
        // Pictures are only made while someone wants them, so after a quiet spell wait for a fresh frame.
        val fresh = if (clean) FrameHub.cleanWanted() else FrameHub.stampedWanted()
        ch.lastWanted = System.currentTimeMillis()
        val cur = ch.current()
        val frame = (if (fresh) cur else null) ?: ch.waitNext(cur?.first ?: -1, 3000)
        if (frame == null) {
            res.text(503, "No picture yet, the camera is off or starting.")
            return
        }
        val extra = if (req.query.containsKey("download"))
            mapOf("Content-Disposition" to "attachment; filename=\"${svc.safeName()} snapshot.jpg\"") else emptyMap()
        res.send(200, "image/jpeg", frame.second, extra)
    }

    private fun bulkDelete(req: HttpServer.Request, res: HttpServer.Response) {
        val b = body(req)
        val names = b.optJSONArray("names") ?: JSONArray()
        val all = b.optBoolean("all")
        var count = 0
        val files = svc.recordingsDir.listFiles { f -> f.name.endsWith(".mp4") } ?: emptyArray()
        val wanted = (0 until names.length()).map { names.getString(it) }.toSet()
        for (f in files) {
            if (!all && f.name !in wanted) continue
            if (f == svc.uploader.activeRecording) continue
            if (f.delete()) count++
            File(f.path + ".uploaded").delete()
        }
        if (count > 0) svc.log("Deleted $count clip(s) from the phone")
        res.json(JSONObject().put("ok", true).put("deleted", count).toString())
    }

    private fun addPeer(req: HttpServer.Request, res: HttpServer.Response) {
        val b = body(req)
        val err = svc.peers.add(b.optString("address"), b.optString("user"), b.optString("password"))
        res.json(JSONObject().put("ok", err == null).put("message", err ?: "Camera added").toString())
    }

    /** /api/peers/<id>/snapshot.jpg  and  DELETE-ish /api/peers/<id>?remove=1 */
    private fun peerRequest(req: HttpServer.Request, res: HttpServer.Response) {
        val rest = req.path.removePrefix("/api/peers/")
        val id = rest.substringBefore('/')
        val what = rest.substringAfter('/', "")
        if (req.query["remove"] == "1") {
            svc.peers.remove(id)
            return res.json("{\"ok\":true}")
        }
        val p = svc.peers.get(id) ?: return res.text(404, "No such camera")
        try {
            when (what) {
                "snapshot.jpg" -> res.send(200, "image/jpeg", svc.peers.get(p, "/snapshot.jpg"))
                "status" -> res.json(svc.peers.get(p, "/api/status").decodeToString())
                else -> res.text(404, "Not found")
            }
        } catch (e: Exception) {
            res.text(503, e.message ?: "Camera not reachable")
        }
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
            "rotate" -> o.put("rotation", svc.rotateQuarter())
            "zoom" -> o.put("zoom", svc.setZoom(req.query["ratio"]?.toFloatOrNull() ?: 1f).toDouble())
            "autorotate" -> { svc.settings.set("orientation", "auto"); svc.settingsChanged(setOf("orientation")) }
            "torch" -> o.put("ok", svc.setTorch(req.query["on"] == "1"))
            "pause" -> {
                svc.setPaused(true)
                val name = svc.settings.str("cameraName")
                o.put("text", if (svc.settings.bool("secureMode"))
                    "⏸ $name is now OFF.\n🛡 Secure mode is still on but can't see anything until the camera is back on. Send *cam on* or *cam secure on*."
                else "⏸ $name is now OFF.")
            }
            "resume" -> { svc.setPaused(false); o.put("text", "▶️ ${svc.settings.str("cameraName")} is back ON.") }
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
            "secure" -> {
                val on = req.query["on"] == "1"
                val name = svc.settings.str("cameraName")
                svc.settings.set("secureMode", on)
                // Secure mode needs the camera running, so switching it on also turns a paused camera back on.
                val wokeUp = on && svc.paused
                if (wokeUp) svc.setPaused(false)
                svc.log(if (on) "Secure mode on: motion alerts will be sent" + (if (wokeUp) " (camera turned back on)" else "") else "Secure mode off")
                o.put("secureMode", on).put("cameraTurnedOn", wokeUp).put("text", when {
                    wokeUp -> "🛡 Secure mode is ON for $name.\n▶️ The camera was off, so I turned it back on. I'll message you on every motion."
                    on -> "🛡 Secure mode is ON for $name. I'll message you on every motion."
                    else -> "🛡 Secure mode is OFF for $name."
                })
            }
            "testwebhook" -> {
                val err = svc.notifier.test()
                o.put("ok", err == null).put("message", err ?: "Sent. Check WhatsApp (or n8n's executions).")
            }
            "checkupdate" -> svc.updater.checkAsync(install = false)
            "installupdate" -> svc.updater.checkAsync(install = true)
            "removeowner" -> {
                if (Updater.isDeviceOwner(svc)) {
                    svc.getSystemService(android.app.admin.DevicePolicyManager::class.java).clearDeviceOwnerApp(svc.packageName)
                    svc.log("Sehra Cam is no longer the device owner")
                }
            }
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

    /** Where the browser can reach the Sehra voice service on the NAS: http(s) base plus the shared token. */
    private fun voiceInfo(): JSONObject {
        val raw = svc.settings.str("voiceUrl").trim()
        val m = Regex("""^(wss?|https?)://([^/?#]+)""").find(raw)
        val base = m?.let {
            val scheme = if (it.groupValues[1] == "wss" || it.groupValues[1] == "https") "https" else "http"
            "$scheme://${it.groupValues[2]}"
        } ?: ""
        return JSONObject()
            .put("enabled", svc.settings.bool("voiceEnabled"))
            .put("url", base)
            .put("token", svc.settings.str("voiceToken"))
            .put("connected", svc.voice.isConnected)
    }
}
