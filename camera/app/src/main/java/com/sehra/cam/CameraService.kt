package com.sehra.cam

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.view.Surface
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.video.FallbackStrategy
import androidx.camera.video.FileOutputOptions
import androidx.camera.video.Quality
import androidx.camera.video.QualitySelector
import androidx.camera.video.Recorder
import androidx.camera.video.Recording
import androidx.camera.video.VideoCapture
import androidx.camera.video.VideoRecordEvent
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleService
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * The whole camera lives here, so it keeps running with the screen off and nobody touching the phone:
 * live MJPEG stream, motion detection, recording in segments, upload to the NAS and the PC dashboard.
 */
class CameraService : LifecycleService() {

    companion object {
        private const val TAG = "CameraService"
        const val PORT = 8080
        private const val CHANNEL = "camera"
        private const val NOTIF_ID = 1

        @Volatile var instance: CameraService? = null
            private set

        fun start(ctx: Context) {
            ContextCompat.startForegroundService(ctx, Intent(ctx, CameraService::class.java))
        }
    }

    lateinit var settings: Settings
        private set
    lateinit var auth: Auth
        private set
    private val main = Handler(Looper.getMainLooper())
    private val analysisExec = Executors.newSingleThreadExecutor()
    private lateinit var server: HttpServer
    private lateinit var dashboard: Dashboard
    lateinit var uploader: NasUploader
        private set
    lateinit var recordingsDir: File
        private set

    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var videoCapture: VideoCapture<Recorder>? = null
    private var recording: Recording? = null
    private var recordingFile: File? = null
    private var segmentStart = 0L
    private var finalizing = false

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    private val motion = MotionDetector()
    @Volatile private var lastFrameAt = 0L
    @Volatile private var lastMotionCheck = 0L
    @Volatile var lastMotionAt = 0L
        private set
    @Volatile var cameraError: String? = null
        private set
    @Volatile var torchOn = false
        private set
    @Volatile var paused = false
        private set
    /** Manual "record now" from the dashboard, until this time (elapsedRealtime). */
    @Volatile private var manualRecordUntil = 0L
    private val events = ArrayDeque<String>()

    private val tsPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        setShadowLayer(3f, 1f, 1f, Color.BLACK)
    }
    private val fileTime = SimpleDateFormat("yyyy-MM-dd_HH-mm-ss", Locale.US)
    private val stampTime = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)

    override fun onCreate() {
        super.onCreate()
        instance = this
        settings = Settings(this)
        auth = Auth(this)
        recordingsDir = File(getExternalFilesDir(Environment.DIRECTORY_MOVIES) ?: filesDir, "recordings").apply { mkdirs() }
        uploader = NasUploader(settings, recordingsDir)
        dashboard = Dashboard(this)
        server = HttpServer(PORT) { req, res -> dashboard.handle(req, res) }
        goForeground()
        acquireLocks()
        server.start()
        bindCamera()
        main.post(tick)
        log("Camera service started")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        super.onStartCommand(intent, flags, startId)
        goForeground()
        // Coming back to the foreground (for example the app was opened after boot) is a good
        // moment to retry a camera that failed to open earlier.
        if (camera == null && !paused) bindCamera()
        return START_STICKY
    }

    override fun onDestroy() {
        instance = null
        main.removeCallbacksAndMessages(null)
        stopSegment()
        provider?.unbindAll()
        server.stop()
        uploader.shutdown()
        analysisExec.shutdown()
        wakeLock?.let { if (it.isHeld) it.release() }
        wifiLock?.let { if (it.isHeld) it.release() }
        FrameHub.clear()
        super.onDestroy()
    }

    // ---------------------------------------------------------------- foreground + locks

    private fun goForeground() {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Camera", NotificationManager.IMPORTANCE_LOW))
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val ip = NetUtil.addresses().firstOrNull() ?: "no network"
        val n: Notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_cam)
            .setContentTitle("Sehra Cam is running")
            .setContentText("Open http://$ip:$PORT on your PC")
            .setOngoing(true)
            .setContentIntent(open)
            .build()
        var type = 0
        if (Build.VERSION.SDK_INT >= 30) {
            type = ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            if (hasPermission(Manifest.permission.RECORD_AUDIO)) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        }
        try {
            ServiceCompat.startForeground(this, NOTIF_ID, n, type)
        } catch (e: Exception) {
            Log.e(TAG, "startForeground failed", e)
            cameraError = "Android didn't let the camera start in the background. Open Sehra Cam on the phone once."
        }
    }

    @SuppressLint("WakelockTimeout")
    private fun acquireLocks() {
        val pm = getSystemService(PowerManager::class.java)
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "SehraCam:camera").apply { acquire() }
        val wm = applicationContext.getSystemService(WifiManager::class.java)
        @Suppress("DEPRECATION")
        wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "SehraCam:wifi").apply { acquire() }
    }

    private fun hasPermission(p: String) = ContextCompat.checkSelfPermission(this, p) == PackageManager.PERMISSION_GRANTED

    // ---------------------------------------------------------------- camera

    fun bindCamera() {
        if (!hasPermission(Manifest.permission.CAMERA)) {
            cameraError = "Camera permission not granted yet. Open Sehra Cam on the phone and tap Allow."
            return
        }
        val future = ProcessCameraProvider.getInstance(this)
        future.addListener({
            try {
                val p = future.get()
                provider = p
                stopSegment()
                p.unbindAll()
                camera = null
                videoCapture = null
                torchOn = false
                motion.reset()
                if (paused) return@addListener

                val rot = when (settings.num("rotation")) {
                    90 -> Surface.ROTATION_90
                    180 -> Surface.ROTATION_180
                    270 -> Surface.ROTATION_270
                    else -> Surface.ROTATION_0
                }
                val w = settings.num("streamWidth")
                val h = w * 9 / 16
                val analysis = ImageAnalysis.Builder()
                    .setResolutionSelector(
                        ResolutionSelector.Builder()
                            .setResolutionStrategy(ResolutionStrategy(Size(w, h), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER))
                            .build(),
                    )
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
                    .setOutputImageRotationEnabled(true)
                    .setTargetRotation(rot)
                    .build()
                analysis.setAnalyzer(analysisExec, ::analyze)

                val quality = when (settings.str("videoQuality")) {
                    "SD" -> Quality.SD
                    "HD" -> Quality.HD
                    else -> Quality.FHD
                }
                val recorder = Recorder.Builder()
                    .setQualitySelector(QualitySelector.from(quality, FallbackStrategy.lowerQualityOrHigherThan(Quality.SD)))
                    .setTargetVideoEncodingBitRate(settings.num("videoBitrateMbps") * 1_000_000)
                    .build()
                val vc = VideoCapture.Builder(recorder).setTargetRotation(rot).build()

                val front = settings.str("lens") == "front"
                var selector = if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
                if (!p.hasCamera(selector)) selector = if (front) CameraSelector.DEFAULT_BACK_CAMERA else CameraSelector.DEFAULT_FRONT_CAMERA

                camera = try {
                    p.bindToLifecycle(this, selector, analysis, vc).also { videoCapture = vc }
                } catch (e: Exception) {
                    Log.w(TAG, "stream + recording together not supported, streaming only", e)
                    log("This camera can't stream and record at once, so recording is off")
                    p.unbindAll()
                    p.bindToLifecycle(this, selector, analysis)
                }
                cameraError = null
                log("Camera on: ${if (front) "front" else "back"}")
            } catch (e: Exception) {
                Log.e(TAG, "camera bind failed", e)
                cameraError = "Couldn't open the camera: ${e.message}"
                main.postDelayed({ if (camera == null && !paused) bindCamera() }, 15000)
            }
        }, ContextCompat.getMainExecutor(this))
    }

    private fun analyze(image: ImageProxy) {
        try {
            val now = SystemClock.elapsedRealtime()
            val minGap = 1000L / settings.num("streamFps").coerceAtLeast(1)
            if (now - lastFrameAt < minGap) return
            lastFrameAt = now
            var bmp = image.toBitmap()
            if (now - lastMotionCheck >= 300) {
                lastMotionCheck = now
                if (motion.check(bmp, settings.num("motionSensitivity"))) {
                    if (now - lastMotionAt > 60_000) log("Motion detected")
                    lastMotionAt = now
                }
            }
            if (settings.bool("timestamp")) {
                if (!bmp.isMutable) bmp = bmp.copy(Bitmap.Config.ARGB_8888, true)
                val c = Canvas(bmp)
                tsPaint.textSize = bmp.height / 24f
                val label = "${settings.str("cameraName")}  ${stampTime.format(Date())}" + if (recording != null) "  ● REC" else ""
                c.drawText(label, bmp.height / 40f, bmp.height - bmp.height / 30f, tsPaint)
            }
            val out = ByteArrayOutputStream(128 * 1024)
            bmp.compress(Bitmap.CompressFormat.JPEG, settings.num("jpegQuality"), out)
            FrameHub.publish(out.toByteArray())
        } catch (e: Exception) {
            Log.w(TAG, "frame failed", e)
        } finally {
            image.close()
        }
    }

    // ---------------------------------------------------------------- recording

    private val tick = object : Runnable {
        override fun run() {
            try {
                evaluateRecording()
            } catch (e: Exception) {
                Log.w(TAG, "tick", e)
            }
            main.postDelayed(this, 1000)
        }
    }

    private fun wantRecording(): Boolean {
        if (paused || videoCapture == null) return false
        val now = SystemClock.elapsedRealtime()
        if (now < manualRecordUntil) return true
        return when (settings.str("recordMode")) {
            "continuous" -> true
            "motion" -> lastMotionAt > 0 && now - lastMotionAt < settings.num("motionHoldSeconds") * 1000L
            else -> false
        }
    }

    private fun evaluateRecording() {
        if (finalizing) return
        val want = wantRecording()
        val rec = recording
        when {
            want && rec == null -> startSegment()
            !want && rec != null -> stopSegment()
            rec != null && SystemClock.elapsedRealtime() - segmentStart > settings.num("segmentMinutes") * 60_000L -> stopSegment()
        }
    }

    @SuppressLint("MissingPermission")
    private fun startSegment() {
        val vc = videoCapture ?: return
        if (recordingsDir.usableSpace < 300L * 1024 * 1024) trimStorage(force = true)
        val name = "${settings.str("cameraName").replace(Regex("[^A-Za-z0-9_-]"), "")}_${fileTime.format(Date())}.mp4"
        val file = File(recordingsDir, name)
        var pending = vc.output.prepareRecording(this, FileOutputOptions.Builder(file).build())
        if (settings.bool("recordAudio") && hasPermission(Manifest.permission.RECORD_AUDIO)) pending = pending.withAudioEnabled()
        recordingFile = file
        uploader.activeRecording = file
        segmentStart = SystemClock.elapsedRealtime()
        recording = pending.start(ContextCompat.getMainExecutor(this)) { ev ->
            if (ev is VideoRecordEvent.Finalize) {
                finalizing = false
                if (ev.hasError() && ev.error != VideoRecordEvent.Finalize.ERROR_SOURCE_INACTIVE) {
                    Log.w(TAG, "recording ended with error ${ev.error}", ev.cause)
                }
                if (file.exists() && file.length() < 1024) file.delete()
                if (uploader.activeRecording == file) uploader.activeRecording = null
                trimStorage(force = false)
                uploader.kick()
            }
        }
        log("Recording started")
    }

    private fun stopSegment() {
        val rec = recording ?: return
        recording = null
        finalizing = true
        rec.stop()
        recordingFile = null
        main.postDelayed({ finalizing = false }, 10_000) // safety net if no Finalize event arrives
    }

    /** Keeps phone storage under the limit by deleting the oldest recordings. */
    private fun trimStorage(force: Boolean) {
        val limit = settings.num("phoneStorageGb") * 1024L * 1024 * 1024
        val files = recordingsDir.listFiles { f -> f.isFile && f.name.endsWith(".mp4") }?.sortedBy { it.name }?.toMutableList() ?: return
        var total = files.sumOf { it.length() }
        while (files.isNotEmpty() && (total > limit || (force && recordingsDir.usableSpace < 500L * 1024 * 1024))) {
            val f = files.removeAt(0)
            if (f == recordingFile) continue
            total -= f.length()
            f.delete()
            File(f.path + ".uploaded").delete()
        }
    }

    // ---------------------------------------------------------------- actions from the dashboard

    fun switchLens(): String {
        settings.set("lens", if (settings.str("lens") == "front") "back" else "front")
        main.post { bindCamera() }
        return settings.str("lens")
    }

    fun setTorch(on: Boolean): Boolean {
        val cam = camera ?: return false
        if (!cam.cameraInfo.hasFlashUnit()) return false
        cam.cameraControl.enableTorch(on)
        torchOn = on
        return true
    }

    fun setPaused(p: Boolean) {
        paused = p
        main.post {
            if (p) {
                stopSegment()
                provider?.unbindAll()
                camera = null
                FrameHub.clear()
                log("Camera paused")
            } else {
                bindCamera()
            }
        }
    }

    fun recordNow(minutes: Int) {
        manualRecordUntil = if (minutes <= 0) 0 else SystemClock.elapsedRealtime() + minutes * 60_000L
        main.post { evaluateRecording() }
    }

    fun settingsChanged(keys: Set<String>) {
        val rebind = setOf("lens", "rotation", "streamWidth", "videoQuality", "videoBitrateMbps")
        if (keys.any { it in rebind }) main.post { bindCamera() }
        if (keys.any { it.startsWith("nas") }) uploader.kick()
        if ("recordAudio" in keys || "segmentMinutes" in keys) main.post { stopSegment() }
    }

    fun log(msg: String) {
        synchronized(events) {
            events.addFirst("${stampTime.format(Date())}  $msg")
            while (events.size > 50) events.removeLast()
        }
    }

    fun status(): JSONObject {
        val now = SystemClock.elapsedRealtime()
        val battery = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.let { it.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) * 100 / it.getIntExtra(BatteryManager.EXTRA_SCALE, 100) } ?: -1
        val plugged = (battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0
        val temp = (battery?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0) / 10.0
        val files = recordingsDir.listFiles { f -> f.name.endsWith(".mp4") } ?: emptyArray()
        val stat = StatFs(recordingsDir.path)
        return JSONObject().apply {
            put("version", BuildConfigHelper.versionName(this@CameraService))
            put("cameraOn", camera != null)
            put("cameraName", settings.str("cameraName"))
            put("paused", paused)
            put("error", cameraError ?: JSONObject.NULL)
            put("lens", settings.str("lens"))
            put("torch", torchOn)
            put("hasFlash", camera?.cameraInfo?.hasFlashUnit() ?: false)
            put("canRecord", videoCapture != null)
            put("recording", recording != null)
            put("recordMode", settings.str("recordMode"))
            put("manualRecordSecondsLeft", ((manualRecordUntil - now) / 1000).coerceAtLeast(0))
            put("motionNow", lastMotionAt > 0 && now - lastMotionAt < 3000)
            put("motionScore", motion.lastScore)
            put("secondsSinceMotion", if (lastMotionAt == 0L) -1 else (now - lastMotionAt) / 1000)
            put("viewers", FrameHub.streamClients)
            put("addresses", JSONArray(NetUtil.addresses()))
            put("port", PORT)
            put("battery", level)
            put("charging", plugged)
            put("temperature", temp)
            put("phoneFiles", files.size)
            put("phoneBytes", files.sumOf { it.length() })
            put("freeBytes", stat.availableBytes)
            put("nasEnabled", settings.bool("nasEnabled"))
            put("nasWaiting", uploader.pending().size)
            put("nasUploading", uploader.currentFile ?: JSONObject.NULL)
            put("nasUploaded", uploader.uploadedCount)
            put("nasError", uploader.lastError ?: JSONObject.NULL)
            put("events", JSONArray(synchronized(events) { events.toList() }))
        }
    }
}

object BuildConfigHelper {
    fun versionName(ctx: Context): String = try {
        ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: "?"
    } catch (_: Exception) {
        "?"
    }
}
