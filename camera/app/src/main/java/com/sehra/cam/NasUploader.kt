package com.sehra.cam

import android.util.Log
import jcifs.CIFSContext
import jcifs.config.PropertyConfiguration
import jcifs.context.BaseContext
import jcifs.smb.NtlmPasswordAuthenticator
import jcifs.smb.SmbFile
import java.io.File
import java.util.Properties
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Copies finished recordings to a shared folder (SMB / Windows file sharing) on the NAS:
 *   \\host\share\folder\<camera name>\<yyyy-MM-dd>\<file>.mp4
 * Files are written as .part first and renamed when complete, so Jellyfin never sees half a file.
 */
class NasUploader(private val settings: Settings, private val recordingsDir: File) {

    private val exec = Executors.newSingleThreadScheduledExecutor()
    @Volatile var busy = false
        private set
    @Volatile var lastError: String? = null
        private set
    @Volatile var lastUploadAt = 0L
        private set
    @Volatile var uploadedCount = 0
        private set
    @Volatile var currentFile: String? = null
        private set

    /** Files that are still being recorded must not be uploaded. */
    @Volatile var activeRecording: File? = null

    init {
        exec.scheduleWithFixedDelay({ runQueue() }, 30, 60, TimeUnit.SECONDS)
    }

    fun kick() {
        exec.execute { runQueue() }
    }

    fun shutdown() = exec.shutdownNow()

    fun pending(): List<File> = recordingsDir.listFiles { f -> f.isFile && f.name.endsWith(".mp4") }
        ?.filter { it != activeRecording && !File(it.path + ".uploaded").exists() }
        ?.sortedBy { it.name } ?: emptyList()

    private fun context(): CIFSContext {
        val props = Properties().apply {
            setProperty("jcifs.smb.client.minVersion", "SMB202")
            setProperty("jcifs.smb.client.maxVersion", "SMB311")
            setProperty("jcifs.smb.client.responseTimeout", "30000")
            setProperty("jcifs.smb.client.soTimeout", "35000")
            setProperty("jcifs.resolveOrder", "DNS,BCAST")
        }
        val base = BaseContext(PropertyConfiguration(props))
        val user = settings.str("nasUser")
        return if (user.isEmpty()) base.withGuestCrendentials()
        else base.withCredentials(NtlmPasswordAuthenticator(settings.str("nasDomain"), user, settings.str("nasPassword")))
    }

    private fun clean(s: String) = s.trim().trim('/', '\\').replace('\\', '/')

    private fun baseUrl(): String {
        val host = clean(settings.str("nasHost")).removePrefix("smb://")
        val share = clean(settings.str("nasShare"))
        val folder = clean(settings.str("nasFolder"))
        val cam = settings.str("cameraName").replace(Regex("[\\\\/:*?\"<>|]"), "").trim().ifEmpty { "Camera 1" }
        val parts = listOf(share, folder, cam).filter { it.isNotEmpty() }
        return "smb://$host/" + parts.joinToString("/") + "/"
    }

    /** Writes and deletes a small test file. Returns null on success or an error message. */
    fun test(): String? {
        if (settings.str("nasHost").isBlank() || settings.str("nasShare").isBlank())
            return "Fill in the NAS address and shared folder name first."
        return try {
            val ctx = context()
            val dir = SmbFile(baseUrl(), ctx)
            if (!dir.exists()) dir.mkdirs()
            val f = SmbFile(dir, "sehracam-test.txt")
            f.openOutputStream().use { it.write("Sehra Cam can write here.\n".toByteArray()) }
            f.delete()
            null
        } catch (e: Exception) {
            Log.w(TAG, "test failed", e)
            explain(e)
        }
    }

    private fun runQueue() {
        if (busy) return
        if (!settings.bool("nasEnabled") || settings.str("nasHost").isBlank() || settings.str("nasShare").isBlank()) return
        busy = true
        try {
            val ctx = context()
            checkResetFile(ctx)
            val files = pending()
            if (files.isEmpty()) return
            for (f in files) {
                if (f == activeRecording || !f.exists()) continue
                currentFile = f.name
                val day = DAY.find(f.name)?.value ?: "unsorted"
                val dir = SmbFile(baseUrl() + day + "/", ctx)
                if (!dir.exists()) dir.mkdirs()
                val part = SmbFile(dir, f.name + ".part")
                part.openOutputStream().use { out ->
                    f.inputStream().use { it.copyTo(out, 256 * 1024) }
                }
                val dest = SmbFile(dir, f.name)
                if (dest.exists()) dest.delete()
                part.renameTo(dest)
                if (settings.bool("keepAfterUpload")) File(f.path + ".uploaded").createNewFile() else f.delete()
                uploadedCount++
                lastUploadAt = System.currentTimeMillis()
                lastError = null
            }
        } catch (e: Exception) {
            Log.w(TAG, "upload failed", e)
            lastError = explain(e)
        } finally {
            currentFile = null
            busy = false
        }
    }

    /** Hook so the server can do things on the phone without touching it, by dropping a file in the camera folder. */
    var onResetLogin: (() -> Unit)? = null

    /** A file named RESET-LOGIN in this camera's folder on the NAS clears the dashboard login. */
    private fun checkResetFile(ctx: CIFSContext) {
        try {
            val f = SmbFile(baseUrl() + "RESET-LOGIN", ctx)
            if (f.exists()) {
                f.delete()
                onResetLogin?.invoke()
            }
        } catch (e: Exception) {
            Log.w(TAG, "reset check failed", e)
        }
    }

    private fun explain(e: Exception): String {
        val msg = (e.message ?: e.javaClass.simpleName)
        return when {
            msg.contains("LOGON_FAILURE", true) || msg.contains("Logon failure", true) -> "The NAS rejected the user name or password."
            msg.contains("BAD_NETWORK_NAME", true) -> "The NAS has no shared folder with that name."
            msg.contains("ACCESS_DENIED", true) -> "The NAS user can't write to that shared folder."
            msg.contains("timed out", true) || msg.contains("connect", true) -> "Couldn't reach the NAS ($msg). Check the address and that file sharing is on."
            else -> msg
        }
    }

    companion object {
        private const val TAG = "NasUploader"
        private val DAY = Regex("\\d{4}-\\d{2}-\\d{2}")
    }
}
