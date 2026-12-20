package com.sehra.cam

import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import org.json.JSONArray
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Keeps Sehra Cam up to date from the GitHub releases.
 * If the app is the phone's device owner, Android installs updates silently. Otherwise the
 * install needs one click on the phone, so it only happens when asked from the dashboard.
 */
class Updater(private val svc: CameraService) {

    companion object {
        private const val TAG = "Updater"
        private const val TAGS = "https://api.github.com/repos/bhrigu-sehra/sehra-dj/git/matching-refs/tags/camera-v"
        private const val DOWNLOAD = "https://github.com/bhrigu-sehra/sehra-dj/releases/download"
        private val CAM_TAG = Regex("""^refs/tags/camera-v1\.0\.(\d+)$""")

        fun isDeviceOwner(ctx: Context): Boolean =
            ctx.getSystemService(DevicePolicyManager::class.java).isDeviceOwnerApp(ctx.packageName)

        fun admin(ctx: Context) = ComponentName(ctx, AdminReceiver::class.java)
    }

    private val exec = Executors.newSingleThreadScheduledExecutor()
    @Volatile var latestBuild = 0
        private set
    @Volatile var latestUrl: String? = null
        private set
    @Volatile var state = "Not checked yet"
        private set
    @Volatile var lastCheck = 0L
        private set
    @Volatile private var working = false

    val currentBuild: Int get() = try {
        @Suppress("DEPRECATION")
        svc.packageManager.getPackageInfo(svc.packageName, 0).versionCode
    } catch (_: Exception) {
        0
    }

    val updateAvailable: Boolean get() = latestBuild > currentBuild

    init {
        // First look 2 minutes after start, then every 6 hours.
        exec.scheduleWithFixedDelay({
            if (svc.settings.bool("autoUpdate")) check(install = isDeviceOwner(svc))
        }, 2, 6 * 60, TimeUnit.MINUTES)
    }

    fun shutdown() = exec.shutdownNow()

    private fun get(url: String): String {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15000
            readTimeout = 20000
            setRequestProperty("Accept", "application/vnd.github+json")
            setRequestProperty("User-Agent", "SehraCam")
        }
        return conn.inputStream.bufferedReader().use { it.readText() }
    }

    fun checkAsync(install: Boolean) = exec.execute { check(install) }

    @Synchronized
    private fun check(install: Boolean) {
        if (working) return
        working = true
        try {
            state = "Checking for updates…"
            // The repo also holds releases of other apps, so camera releases can fall off a page of
            // "latest releases". The list of camera-v tags always has all of them.
            val tags = JSONArray(get(TAGS))
            var best = 0
            for (i in 0 until tags.length()) {
                val ref = tags.getJSONObject(i).optString("ref")
                val n = CAM_TAG.find(ref)?.groupValues?.get(1)?.toIntOrNull() ?: continue
                if (n > best) best = n
            }
            val bestUrl: String? = if (best > 0) "$DOWNLOAD/camera-v1.0.$best/SehraCam-1.0.$best.apk" else null
            lastCheck = System.currentTimeMillis()
            latestBuild = best
            latestUrl = bestUrl
            if (!updateAvailable) {
                state = "Up to date"
                return
            }
            state = "Version 1.0.$best is available"
            if (install) download(bestUrl!!)?.let { installApk(it) }
        } catch (e: Exception) {
            Log.w(TAG, "update check failed", e)
            state = "Couldn't check for updates: ${e.message}"
        } finally {
            working = false
        }
    }

    private fun download(url: String): File? {
        state = "Downloading version 1.0.$latestBuild…"
        val file = File(svc.cacheDir, "update.apk")
        var conn = URL(url).openConnection() as HttpURLConnection
        conn.instanceFollowRedirects = true
        conn.connectTimeout = 15000
        conn.readTimeout = 60000
        conn.setRequestProperty("User-Agent", "SehraCam")
        // GitHub sends the file from another host; follow up to 5 redirects by hand to be safe.
        repeat(5) {
            val code = conn.responseCode
            if (code in 300..399) {
                val next = conn.getHeaderField("Location") ?: return@repeat
                conn.disconnect()
                conn = (URL(URL(url), next).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 15000
                    readTimeout = 60000
                    setRequestProperty("User-Agent", "SehraCam")
                }
            }
        }
        if (conn.responseCode != 200) {
            state = "Download failed (HTTP ${conn.responseCode})"
            return null
        }
        conn.inputStream.use { ins -> file.outputStream().use { ins.copyTo(it, 256 * 1024) } }
        return file
    }

    private fun installApk(apk: File) {
        state = "Installing version 1.0.$latestBuild…"
        svc.log("Installing update 1.0.$latestBuild")
        val installer = svc.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(svc.packageName)
        if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("sehracam.apk", 0, apk.length()).use { out ->
                apk.inputStream().use { it.copyTo(out, 256 * 1024) }
                session.fsync(out)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val pi = PendingIntent.getBroadcast(svc, id, Intent(svc, InstallReceiver::class.java), flags)
            session.commit(pi.intentSender)
        }
    }
}

/** Gets the result of an update install. Without device owner, Android asks for one click on the phone. */
class InstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -999)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                try { context.startActivity(confirm) } catch (e: Exception) { Log.w("InstallReceiver", "can't show prompt", e) }
                CameraService.instance?.log("Update is waiting for a click on the phone (Install)")
            }
            PackageInstaller.STATUS_SUCCESS -> CameraService.instance?.log("Update installed")
            else -> CameraService.instance?.log(
                "Update failed ($status): ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}",
            )
        }
    }
}
