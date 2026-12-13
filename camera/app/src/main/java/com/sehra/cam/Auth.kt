package com.sehra.cam

import android.content.Context
import android.os.SystemClock
import android.util.Base64
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Dashboard login. The password is stored only as a salted SHA-256 hash. A successful login
 * gets a random session token in a cookie, kept for 30 days and surviving app restarts.
 * Other apps (VLC, Frigate, ...) can still use Basic auth or ?key=<password> on the stream.
 */
class Auth(context: Context) {
    private val prefs = context.getSharedPreferences("sehracam_auth", Context.MODE_PRIVATE)
    private val random = SecureRandom()
    private var failures = 0
    private var lockedUntil = 0L

    companion object {
        const val COOKIE = "sehracam_session"
        const val MAX_AGE_SECONDS = 30 * 24 * 3600
        private const val MAX_SESSIONS = 20
    }

    val isSetUp: Boolean get() = prefs.getString("hash", null) != null
    val user: String get() = prefs.getString("user", "") ?: ""

    fun setCredentials(user: String, password: String) {
        val salt = ByteArray(16).also { random.nextBytes(it) }
        prefs.edit()
            .putString("user", user.trim())
            .putString("salt", b64(salt))
            .putString("hash", hash(salt, password))
            .putStringSet("sessions", emptySet()) // changing the password logs everyone out
            .apply()
    }

    /** Forgets the login, so the next visit to the dashboard asks to create a new one. */
    fun reset() {
        val key = prefs.getString("apiKey", null)
        prefs.edit().clear().apply()
        if (key != null) prefs.edit().putString("apiKey", key).apply()
        failures = 0
        lockedUntil = 0
    }

    fun checkPassword(password: String): Boolean {
        val salt = prefs.getString("salt", null) ?: return false
        val expected = prefs.getString("hash", null) ?: return false
        return MessageDigest.isEqual(expected.toByteArray(), hash(Base64.decode(salt, Base64.NO_WRAP), password).toByteArray())
    }

    /** Returns a new session token, or null if the login is wrong or locked out for now. */
    @Synchronized
    fun login(user: String, password: String): String? {
        val now = SystemClock.elapsedRealtime()
        if (now < lockedUntil) return null
        val ok = user.trim().equals(this.user, ignoreCase = true) && checkPassword(password)
        if (!ok) {
            failures++
            if (failures >= 8) {
                lockedUntil = now + 5 * 60_000L
                failures = 0
            }
            Thread.sleep(800)
            return null
        }
        failures = 0
        val token = b64(ByteArray(24).also { random.nextBytes(it) }).replace('+', '-').replace('/', '_').trimEnd('=')
        val stamp = System.currentTimeMillis() / 1000
        val sessions = validSessions().toMutableList()
        sessions += "$token:$stamp"
        prefs.edit().putStringSet("sessions", sessions.takeLast(MAX_SESSIONS).toSet()).apply()
        return token
    }

    val lockedOut: Boolean get() = SystemClock.elapsedRealtime() < lockedUntil

    fun logout(token: String?) {
        if (token == null) return
        prefs.edit().putStringSet("sessions", validSessions().filterNot { it.startsWith("$token:") }.toSet()).apply()
    }

    fun validToken(token: String?): Boolean {
        if (token.isNullOrEmpty()) return false
        return validSessions().any { it.startsWith("$token:") }
    }

    private fun validSessions(): List<String> {
        val now = System.currentTimeMillis() / 1000
        return (prefs.getStringSet("sessions", emptySet()) ?: emptySet())
            .filter { (it.substringAfterLast(':').toLongOrNull() ?: 0) + MAX_AGE_SECONDS > now }
            .sortedBy { it.substringAfterLast(':').toLongOrNull() ?: 0 }
    }

    /** Key for automations (n8n): sent as the X-Api-Key header or ?apikey=. Made on first use. */
    val apiKey: String
        get() = prefs.getString("apiKey", null) ?: newApiKey()

    fun newApiKey(): String {
        val k = b64(ByteArray(18).also { random.nextBytes(it) }).replace('+', '-').replace('/', '_').trimEnd('=')
        prefs.edit().putString("apiKey", k).apply()
        return k
    }

    private fun apiKeyMatches(k: String?) =
        !k.isNullOrEmpty() && MessageDigest.isEqual(k.toByteArray(), apiKey.toByteArray())

    /** Is this request allowed in? Session cookie, API key, Basic auth, or ?key=. */
    fun allowed(req: HttpServer.Request): Boolean {
        if (apiKeyMatches(req.headers["x-api-key"]) || apiKeyMatches(req.query["apikey"])) return true
        if (!isSetUp) return false
        if (validToken(cookie(req, COOKIE))) return true
        req.query["key"]?.let { if (checkPassword(it)) return true }
        val h = req.headers["authorization"] ?: return false
        if (!h.startsWith("Basic ", ignoreCase = true)) return false
        return try {
            val decoded = String(Base64.decode(h.substring(6).trim(), Base64.DEFAULT))
            checkPassword(decoded.substringAfter(':'))
        } catch (_: Exception) {
            false
        }
    }

    fun cookie(req: HttpServer.Request, name: String): String? =
        req.headers["cookie"]?.split(';')?.map { it.trim() }?.firstOrNull { it.startsWith("$name=") }?.substringAfter('=')

    private fun hash(salt: ByteArray, password: String): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update(salt)
        var out = md.digest(password.toByteArray())
        repeat(20_000) { out = MessageDigest.getInstance("SHA-256").digest(out + salt) }
        return b64(out)
    }

    private fun b64(b: ByteArray) = Base64.encodeToString(b, Base64.NO_WRAP)
}
