package com.sehra.cam

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Other Sehra Cam phones, so one dashboard can show every camera at once.
 * Phones announce themselves on the Wi-Fi (mDNS), and the dashboard lets you add them with
 * their login. This phone then fetches their pictures for you, so your browser only signs in once.
 */
class Peers(private val svc: CameraService) {

    companion object {
        private const val TAG = "Peers"
        private const val TYPE = "_sehracam._tcp."
    }

    data class Peer(val id: String, var name: String, var address: String, var user: String, var password: String) {
        @Volatile var token: String? = null
        @Volatile var online = false
        @Volatile var lastError: String? = null
        fun base() = "http://" + address.removePrefix("http://").trimEnd('/')
    }

    private val prefs = svc.getSharedPreferences("sehracam_peers", Context.MODE_PRIVATE)
    private val peers = ConcurrentHashMap<String, Peer>()
    /** Cameras seen on the network: name to "ip:port". */
    val discovered = ConcurrentHashMap<String, String>()
    private val nsd = svc.getSystemService(NsdManager::class.java)
    private var multicastLock: WifiManager.MulticastLock? = null
    private var registered: NsdManager.RegistrationListener? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private val resolveQueue = ArrayDeque<NsdServiceInfo>()
    private var resolving = false
    private var myServiceName: String? = null

    init {
        load()
    }

    // ------------------------------------------------------------ saved cameras

    private fun load() {
        try {
            val arr = JSONArray(prefs.getString("peers", "[]"))
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                val p = Peer(o.getString("id"), o.optString("name"), o.getString("address"), o.optString("user"), o.optString("password"))
                peers[p.id] = p
            }
        } catch (_: Exception) {
        }
    }

    private fun save() {
        val arr = JSONArray()
        peers.values.sortedBy { it.name.lowercase() }.forEach {
            arr.put(JSONObject().put("id", it.id).put("name", it.name).put("address", it.address).put("user", it.user).put("password", it.password))
        }
        prefs.edit().putString("peers", arr.toString()).apply()
    }

    fun list(): JSONArray {
        val arr = JSONArray()
        peers.values.sortedBy { it.name.lowercase() }.forEach {
            arr.put(JSONObject().put("id", it.id).put("name", it.name).put("address", it.address).put("online", it.online).put("error", it.lastError ?: JSONObject.NULL))
        }
        return arr
    }

    fun discoveredJson(): JSONArray {
        val known = peers.values.map { it.address.removePrefix("http://").trimEnd('/') }.toSet()
        val arr = JSONArray()
        discovered.forEach { (name, addr) -> if (addr !in known) arr.put(JSONObject().put("name", name).put("address", addr)) }
        return arr
    }

    /** Adds a camera after checking the login works. Returns null on success or a message. */
    fun add(address: String, user: String, password: String): String? {
        val addr = address.trim().removePrefix("http://").trimEnd('/').let { if (it.contains(':')) it else "$it:${CameraService.PORT}" }
        val p = Peer(UUID.randomUUID().toString().take(8), addr, addr, user.trim(), password)
        if (!login(p)) return p.lastError ?: "Couldn't sign in to that camera."
        try {
            val st = JSONObject(get(p, "/api/status").decodeToString())
            p.name = st.optString("cameraName", addr)
        } catch (_: Exception) {
        }
        peers.values.removeAll { it.address == p.address }
        peers[p.id] = p
        save()
        svc.log("Added camera ${p.name}")
        return null
    }

    fun remove(id: String) {
        peers.remove(id)?.let { svc.log("Removed camera ${it.name}") }
        save()
    }

    fun get(id: String): Peer? = peers[id]

    // ------------------------------------------------------------ talking to other cameras

    private fun login(p: Peer): Boolean {
        return try {
            val c = (URL(p.base() + "/api/login").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = 4000
                readTimeout = 6000
                setRequestProperty("Content-Type", "application/json")
            }
            c.outputStream.use { it.write(JSONObject().put("user", p.user).put("password", p.password).toString().toByteArray()) }
            if (c.responseCode != 200) {
                p.lastError = "Wrong user name or password for ${p.address}."
                p.online = true
                return false
            }
            p.token = c.headerFields["Set-Cookie"]?.firstOrNull { it.startsWith(Auth.COOKIE + "=") }
                ?.substringAfter('=')?.substringBefore(';')
            p.online = true
            p.lastError = null
            p.token != null
        } catch (e: Exception) {
            p.online = false
            p.lastError = "Can't reach ${p.address}."
            false
        }
    }

    /** GET a path from another camera, signing in again if needed. */
    fun get(p: Peer, path: String): ByteArray {
        for (attempt in 0..1) {
            if (p.token == null && !login(p)) throw IllegalStateException(p.lastError)
            val c = (URL(p.base() + path).openConnection() as HttpURLConnection).apply {
                connectTimeout = 4000
                readTimeout = 8000
                setRequestProperty("Cookie", "${Auth.COOKIE}=${p.token}")
            }
            when (c.responseCode) {
                200 -> {
                    p.online = true
                    p.lastError = null
                    return c.inputStream.use { it.readBytes() }
                }
                401 -> p.token = null
                else -> throw IllegalStateException("HTTP ${c.responseCode}")
            }
        }
        throw IllegalStateException(p.lastError ?: "Not signed in")
    }

    // ------------------------------------------------------------ finding cameras on the Wi-Fi

    fun start() {
        try {
            val wm = svc.applicationContext.getSystemService(WifiManager::class.java)
            multicastLock = wm.createMulticastLock("SehraCam:nsd").apply { setReferenceCounted(false); acquire() }
            announce()
            discover()
        } catch (e: Exception) {
            Log.w(TAG, "nsd start failed", e)
        }
    }

    fun stop() {
        try { registered?.let { nsd.unregisterService(it) } } catch (_: Exception) {}
        try { discovery?.let { nsd.stopServiceDiscovery(it) } } catch (_: Exception) {}
        multicastLock?.let { if (it.isHeld) it.release() }
    }

    /** Re-announce under a new name after the camera is renamed. */
    fun rename() {
        try { registered?.let { nsd.unregisterService(it) } } catch (_: Exception) {}
        registered = null
        announce()
    }

    private fun announce() {
        val info = NsdServiceInfo().apply {
            serviceName = svc.settings.str("cameraName").ifBlank { "Camera" }
            serviceType = TYPE
            port = CameraService.PORT
        }
        val l = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(i: NsdServiceInfo) { myServiceName = i.serviceName }
            override fun onRegistrationFailed(i: NsdServiceInfo, code: Int) { Log.w(TAG, "register failed $code") }
            override fun onServiceUnregistered(i: NsdServiceInfo) {}
            override fun onUnregistrationFailed(i: NsdServiceInfo, code: Int) {}
        }
        registered = l
        nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, l)
    }

    private fun discover() {
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(t: String) {}
            override fun onDiscoveryStopped(t: String) {}
            override fun onStartDiscoveryFailed(t: String, code: Int) { Log.w(TAG, "discovery failed $code") }
            override fun onStopDiscoveryFailed(t: String, code: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                if (info.serviceName == myServiceName) return
                synchronized(resolveQueue) { resolveQueue.addLast(info) }
                resolveNext()
            }
            override fun onServiceLost(info: NsdServiceInfo) { discovered.remove(info.serviceName) }
        }
        discovery = l
        nsd.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, l)
    }

    private fun resolveNext() {
        val next = synchronized(resolveQueue) {
            if (resolving || resolveQueue.isEmpty()) return
            resolving = true
            resolveQueue.removeFirst()
        }
        @Suppress("DEPRECATION")
        nsd.resolveService(next, object : NsdManager.ResolveListener {
            override fun onServiceResolved(info: NsdServiceInfo) {
                val host = info.host?.hostAddress
                val mine = NetUtil.addresses()
                if (host != null && host !in mine && !host.contains(':')) discovered[info.serviceName] = "$host:${info.port}"
                synchronized(resolveQueue) { resolving = false }
                resolveNext()
            }
            override fun onResolveFailed(info: NsdServiceInfo, code: Int) {
                synchronized(resolveQueue) { resolving = false }
                resolveNext()
            }
        })
    }
}
