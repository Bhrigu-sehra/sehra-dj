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
import android.graphics.RectF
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
import android.view.OrientationEventListener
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
    lateinit var updater: Updater
        private set
    lateinit var peers: Peers
        private set
    lateinit var notifier: Notifier
        private set
    lateinit var voice: VoiceClient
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
    private var imageAnalysis: ImageAnalysis? = null
    private var orientationListener: OrientationEventListener? = null
    /** Rotation picked from how the phone is lying (used when the orientation setting is "auto"). */
    @Volatile private var autoRotation = Surface.ROTATION_0
    private var pendingRotation = Surface.ROTATION_0
    private var pendingSince = 0L
    private var recording: Recording? = null
    private var recordingFile: File? = null
    private var segmentStart = 0L
    private var finalizing = false

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    private val motion = MotionDetector()
    @Volatile private var lastFrameAt = 0L
    /** When the camera last handed over any picture at all, and when it was last (re)started. */
    @Volatile private var lastImageAt = 0L
    @Volatile private var boundAt = 0L
    private var watchdogRestarts = 0
    /** Steps down after repeated freezes: 0 normal, 1 video at HD, 2 live view only (no recording). */
    private var degrade = 0
    /** Picture quality the camera is running at now: false = low (cool), true = best. */
    @Volatile var hiRes = false
        private set
    private var lastProfileSwitch = 0L
    private var degradeLens = ""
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
        typeface = android.graphics.Typeface.create(android.graphics.Typeface.DEFAULT, android.graphics.Typeface.BOLD)
    }
    private val boxPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(120, 0, 0, 0) }
    private val recPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(255, 77, 94) }
    private val fileTime = SimpleDateFormat("yyyy-MM-dd HH-mm-ss", Locale.US)
    private val stampTime = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)

    override fun onCreate() {
        super.onCreate()
        instance = this
        settings = Settings(this)
        auth = Auth(this)
        updater = Updater(this)
        peers = Peers(this)
        notifier = Notifier(this)
        voice = VoiceClient(this)
        recordingsDir = File(getExternalFilesDir(Environment.DIRECTORY_MOVIES) ?: filesDir, "recordings").apply { mkdirs() }
        uploader = NasUploader(settings, recordingsDir)
        uploader.onResetLogin = { auth.reset(); log("Dashboard login cleared from the NAS. Open the dashboard to set a new one.") }
        dashboard = Dashboard(this)
        server = HttpServer(PORT) { req, res -> dashboard.handle(req, res) }
        goForeground()
        acquireLocks()
        startOrientationListener()
        server.start()
        peers.start()
        grantOwnPermissions()
        voice.sync()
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
        orientationListener?.disable()
        server.stop()
        peers.stop()
        updater.shutdown()
        notifier.shutdown()
        voice.stop()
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
                imageAnalysis = null
                torchOn = false
                motion.reset()
                if (paused) return@addListener

                val rot = effectiveRotation()
                val want = wantHiRes()
                hiRes = want
                lastProfileSwitch = SystemClock.elapsedRealtime()
                // Low quality most of the time keeps the phone cool. Best quality only when it matters.
                val w = if (want) settings.num("streamWidth") else 640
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
                imageAnalysis = analysis

                val lensNow = settings.str("lens")
                if (lensNow != degradeLens) { degrade = 0; degradeLens = lensNow }
                val quality = if (!want) Quality.SD else if (degrade >= 1) Quality.HD else when (settings.str("videoQuality")) {
                    "SD" -> Quality.SD
                    "HD" -> Quality.HD
                    else -> Quality.FHD
                }
                val recorder = Recorder.Builder()
                    .setQualitySelector(QualitySelector.from(quality, FallbackStrategy.lowerQualityOrHigherThan(Quality.SD)))
                    .setTargetVideoEncodingBitRate(if (want) settings.num("videoBitrateMbps") * 1_000_000 else 1_000_000)
                    .build()
                val vc = VideoCapture.Builder(recorder).setTargetRotation(rot).build()

                val front = settings.str("lens") == "front"
                var selector = if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
                if (!p.hasCamera(selector)) selector = if (front) CameraSelector.DEFAULT_BACK_CAMERA else CameraSelector.DEFAULT_FRONT_CAMERA

                camera = try {
                    if (degrade >= 2) throw IllegalStateException("live view only after repeated freezes")
                    p.bindToLifecycle(this, selector, analysis, vc).also { videoCapture = vc }
                } catch (e: Exception) {
                    Log.w(TAG, "stream + recording together not supported, streaming only", e)
                    log("This camera can't stream and record at once, so recording is off")
                    p.unbindAll()
                    p.bindToLifecycle(this, selector, analysis)
                }
                cameraError = null
                boundAt = SystemClock.elapsedRealtime()
                // If Android takes the camera away or it fails, start it again.
                camera?.cameraInfo?.cameraState?.removeObservers(this)
                camera?.cameraInfo?.cameraState?.observe(this) { cs ->
                    val err = cs.error ?: return@observe
                    log("Camera problem (code ${err.code}), restarting it")
                    main.postDelayed({ if (!paused) bindCamera() }, 3000)
                }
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
            lastImageAt = now
            // Webcam use (Meet, OBS) wants smooth video, so speed up while someone watches the clean feed.
            // Save power: nobody watching means no JPEG work at all, only a few motion checks a second.
            val wantClean = FrameHub.cleanWanted()
            val wantStamped = FrameHub.stampedWanted()
            val watching = wantClean || wantStamped
            val needMotion = settings.str("recordMode") == "motion" || settings.bool("secureMode")
            val fps = when {
                wantClean -> maxOf(settings.num("streamFps"), settings.num("webcamFps"))
                watching -> settings.num("streamFps")
                needMotion -> 3
                else -> 1
            }
            val capped = when (heatLevel) {
                2 -> minOf(fps, 3)
                1 -> minOf(fps, 8)
                else -> fps
            }
            val minGap = 1000L / capped.coerceAtLeast(1)
            if (now - lastFrameAt < minGap - 5) return
            lastFrameAt = now
            if (!watching && !needMotion) return
            var bmp = image.toBitmap()
            if (now - lastMotionCheck >= 300) {
                lastMotionCheck = now
                if (motion.check(bmp, settings.num("motionSensitivity"))) {
                    if (now - lastMotionAt > 60_000) log("Motion detected")
                    lastMotionAt = now
                    notifier.motion(motion.lastScore)
                }
            }
            if (!watching) return
            val quality = settings.num("jpegQuality")
            val stamp = settings.bool("timestamp")
            if (wantClean || (!stamp && wantStamped)) {
                val clean = encode(bmp, quality)
                FrameHub.clean.publish(clean)
                if (!stamp) FrameHub.stamped.publish(clean)
            }
            if (stamp && wantStamped) {
                if (!bmp.isMutable) bmp = bmp.copy(Bitmap.Config.ARGB_8888, true)
                drawStamp(bmp)
                FrameHub.stamped.publish(encode(bmp, quality))
            }
        } catch (e: Exception) {
            Log.w(TAG, "frame failed", e)
        } finally {
            image.close()
        }
    }

    private fun encode(bmp: Bitmap, quality: Int): ByteArray {
        val out = ByteArrayOutputStream(128 * 1024)
        bmp.compress(Bitmap.CompressFormat.JPEG, quality, out)
        return out.toByteArray()
    }

    /** Small label in the top-left corner: camera name, date and time, and a red dot while recording. */
    private fun drawStamp(bmp: Bitmap) {
        val c = Canvas(bmp)
        val size = bmp.height / 30f
        tsPaint.textSize = size
        tsPaint.clearShadowLayer()
        val label = "${settings.str("cameraName")}  ·  ${stampTime.format(Date())}"
        val pad = size * 0.55f
        val dot = if (recording != null) size * 1.1f else 0f
        val w = tsPaint.measureText(label) + pad * 2 + dot
        val h = size + pad * 1.4f
        val x = size * 0.8f
        val y = size * 0.8f
        c.drawRoundRect(RectF(x, y, x + w, y + h), h / 2, h / 2, boxPaint)
        if (dot > 0) c.drawCircle(x + pad + size * 0.35f, y + h / 2, size * 0.3f, recPaint)
        c.drawText(label, x + pad + dot, y + h / 2 + size * 0.36f, tsPaint)
    }

    // ---------------------------------------------------------------- recording

    /** 0 normal, 1 warm (live view slowed to 8 fps), 2 hot (3 fps). Based on the battery temperature. */
    @Volatile var heatLevel = 0
        private set
    private var lastHeatCheck = 0L

    private fun checkHeat() {
        val now = SystemClock.elapsedRealtime()
        if (now - lastHeatCheck < 20_000) return
        lastHeatCheck = now
        val b = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
        val t = b.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) / 10.0
        val level = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) * 100 / b.getIntExtra(BatteryManager.EXTRA_SCALE, 100).coerceAtLeast(1)
        val charging = b.getIntExtra(BatteryManager.EXTRA_STATUS, 0).let { it == BatteryManager.BATTERY_STATUS_CHARGING || it == BatteryManager.BATTERY_STATUS_FULL } ||
            b.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
        if (level >= 0) notifier.battery(level, charging)
        // Step up at 42 and 45 °C, step back down only once it has cooled a couple of degrees.
        val heat = when {
            t >= 45 -> 2
            t >= 42 -> maxOf(1, if (heatLevel == 2 && t >= 43) 2 else 1)
            t >= 40 && heatLevel >= 1 -> 1
            else -> 0
        }
        if (heat != heatLevel) {
            heatLevel = heat
            log(when (heat) {
                2 -> "Phone is hot (${t}°C): live view slowed to 3 frames a second"
                1 -> "Phone is warm (${t}°C): live view slowed to 8 frames a second"
                else -> "Phone has cooled down (${t}°C): live view back to normal"
            })
        }
    }

    /**
     * Secure mode: low quality while all is quiet, best quality from the moment motion is seen
     * until a minute after it stops. Otherwise always low, except while the webcam feed is in use.
     */
    private fun wantHiRes(): Boolean {
        val now = SystemClock.elapsedRealtime()
        if (FrameHub.cleanWanted()) return true
        if (now < manualRecordUntil) return true
        if (settings.bool("secureMode") && lastMotionAt > 0 && now - lastMotionAt < 60_000) return true
        return false
    }

    private fun checkProfile() {
        if (paused || camera == null) return
        val want = wantHiRes()
        if (want == hiRes) return
        val now = SystemClock.elapsedRealtime()
        // Going up is urgent (someone is there); going down can wait so it doesn't flip back and forth.
        if (!want && now - lastProfileSwitch < 30_000) return
        if (want && now - lastProfileSwitch < 3_000) return
        log(if (want) "Motion: switching to best quality" else "Quiet for a minute: back to low quality")
        bindCamera()
    }

    /** The picture froze: no frames for 15 seconds while the camera should be running. Restart it. */
    private fun checkFrozen() {
        if (paused || camera == null) return
        val now = SystemClock.elapsedRealtime()
        if (now - boundAt < 15_000 || now - maxOf(lastImageAt, boundAt) < 15_000) return
        watchdogRestarts++
        if (settings.str("lens") != "front" && lastImageAt < boundAt) {
            // The back camera gave nothing at all: don't leave the house unwatched, use the front one.
            settings.set("lens", "front")
            log("Back camera isn't giving a picture, switched to the front camera")
            notifier.problem("⚠️ ${settings.str("cameraName")}: the back camera stopped giving a picture, so I switched to the front camera.")
            boundAt = now
            bindCamera()
            return
        }
        // Some phones freeze one camera when it streams and records at full quality together. Step down.
        if (lastImageAt < boundAt && degrade < 2) degrade++
        log("Camera stopped sending pictures, restarting it" + when (degrade) { 1 -> " with HD recording"; 2 -> " with live view only, recording off"; else -> "" })
        boundAt = now
        bindCamera()
    }

    private val tick = object : Runnable {
        override fun run() {
            try {
                checkHeat()
                checkZoomTimeout()
                checkFrozen()
                checkProfile()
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
        val onMotion = lastMotionAt > 0 && now - lastMotionAt < settings.num("motionHoldSeconds") * 1000L
        return when (settings.str("recordMode")) {
            "continuous" -> true
            "motion" -> onMotion
            // Secure mode always keeps a clip of what set off the alert, even with recording off.
            else -> settings.bool("secureMode") && onMotion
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
        val name = "${safeName()} ${fileTime.format(Date())}.mp4"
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

    @Volatile private var zoomChangedAt = 0L

    /** Real camera zoom (sharper than zooming the picture in the browser). Also applies to recordings. */
    fun setZoom(ratio: Float): Float {
        val cam = camera ?: return 1f
        val zs = cam.cameraInfo.zoomState.value ?: return 1f
        val r = ratio.coerceIn(zs.minZoomRatio, zs.maxZoomRatio)
        cam.cameraControl.setZoomRatio(r)
        zoomChangedAt = SystemClock.elapsedRealtime()
        return r
    }

    fun zoomInfo(): Triple<Float, Float, Float> {
        val zs = camera?.cameraInfo?.zoomState?.value ?: return Triple(1f, 1f, 1f)
        return Triple(zs.zoomRatio, zs.minZoomRatio, zs.maxZoomRatio)
    }

    /** Go back to the full view 10 minutes after the last zoom, so the camera isn't left zoomed in by accident. */
    private fun checkZoomTimeout() {
        val (z, min, _) = zoomInfo()
        if (z > min + 0.01f && SystemClock.elapsedRealtime() - zoomChangedAt > 10 * 60_000L) {
            camera?.cameraControl?.setZoomRatio(min)
            log("Zoom back to the full view")
        }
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

    // ---------------------------------------------------------------- orientation

    private fun degreesToSurface(d: Int) = when (((d % 360) + 360) % 360) {
        90 -> Surface.ROTATION_90
        180 -> Surface.ROTATION_180
        270 -> Surface.ROTATION_270
        else -> Surface.ROTATION_0
    }

    private fun surfaceToDegrees(r: Int) = when (r) {
        Surface.ROTATION_90 -> 90
        Surface.ROTATION_180 -> 180
        Surface.ROTATION_270 -> 270
        else -> 0
    }

    fun effectiveRotation(): Int {
        val o = settings.str("orientation")
        return if (o == "auto") autoRotation else degreesToSurface(o.toIntOrNull() ?: 0)
    }

    /** Watches how the phone is lying, so the picture is the right way up on its own. */
    private fun startOrientationListener() {
        val l = object : OrientationEventListener(this) {
            override fun onOrientationChanged(deg: Int) {
                if (deg == ORIENTATION_UNKNOWN) return // lying flat: keep what we had
                val r = when (deg) {
                    in 60..120 -> Surface.ROTATION_270
                    in 150..210 -> Surface.ROTATION_180
                    in 240..300 -> Surface.ROTATION_90
                    in 0..30, in 330..359 -> Surface.ROTATION_0
                    else -> return // in between two positions, wait
                }
                val now = SystemClock.elapsedRealtime()
                if (r != pendingRotation) {
                    pendingRotation = r
                    pendingSince = now
                    return
                }
                if (r != autoRotation && now - pendingSince > 2000) {
                    autoRotation = r
                    if (settings.str("orientation") == "auto") main.post { applyRotation() }
                }
            }
        }
        if (l.canDetectOrientation()) {
            l.enable()
            orientationListener = l
        }
    }

    /** Turns the picture without restarting the camera. A clip being recorded keeps its rotation; the next one uses the new one. */
    fun applyRotation() {
        val r = effectiveRotation()
        imageAnalysis?.targetRotation = r
        videoCapture?.targetRotation = r
        motion.reset()
        log("Picture turned to ${surfaceToDegrees(r)}°")
    }

    /** Rotate button on the dashboard: turn a quarter turn from wherever it is now. */
    fun rotateQuarter(): Int {
        val next = (surfaceToDegrees(effectiveRotation()) + 90) % 360
        settings.set("orientation", next.toString())
        main.post { applyRotation() }
        return next
    }

    /** As device owner the app can grant its own permissions, so nobody has to click "Allow". */
    private fun grantOwnPermissions() {
        if (!Updater.isDeviceOwner(this)) return
        val dpm = getSystemService(android.app.admin.DevicePolicyManager::class.java)
        for (p in listOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)) {
            try {
                dpm.setPermissionGrantState(Updater.admin(this), packageName, p, android.app.admin.DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED)
            } catch (e: Exception) {
                Log.w(TAG, "grant $p failed", e)
            }
        }
    }

    fun settingsChanged(keys: Set<String>) {
        if ("cameraName" in keys) peers.rename()
        if (keys.any { it.startsWith("voice") } || "cameraName" in keys) voice.restart()
        if ("orientation" in keys) main.post { applyRotation() }
        val rebind = setOf("lens", "streamWidth", "videoQuality", "videoBitrateMbps")
        if (keys.any { it in rebind }) main.post { bindCamera() }
        if (keys.any { it.startsWith("nas") }) uploader.kick()
        if ("recordAudio" in keys || "segmentMinutes" in keys) main.post { stopSegment() }
    }

    /** Camera name made safe for file and folder names, e.g. "Camera 1". */
    /** A short message for WhatsApp: on or off, battery, heat, recording. */
    fun summary(): String {
        val s = status()
        val state = when {
            s.optBoolean("paused") -> "⏸ Camera is off (paused)"
            s.opt("error") is String -> "⚠️ ${s.optString("error")}"
            else -> "🟢 Camera is on (${s.optString("lens")} camera)"
        }
        val mins = s.optLong("secondsSinceMotion", -1).let { if (it < 0) "none yet" else if (it < 60) "${it}s ago" else "${it / 60} min ago" }
        return buildString {
            appendLine("📷 ${settings.str("cameraName")}")
            appendLine(state)
            appendLine("🔋 Battery ${s.optInt("battery")}%" + if (s.optBoolean("charging")) " (charging)" else "")
            appendLine("🌡 ${s.optDouble("temperature")}°C" + when (heatLevel) { 2 -> " (hot, live view slowed)"; 1 -> " (warm)"; else -> "" })
            val mode = s.optString("recordMode").let { if (it == "off" && settings.bool("secureMode")) "on motion (secure mode)" else it }
            appendLine("🎥 Recording: $mode" + if (s.optBoolean("recording")) ", recording now" else "")
            appendLine("🛡 Secure mode: " + when {
                !settings.bool("secureMode") -> "off"
                paused -> "on, but the camera is off so it can't see anything"
                else -> "on"
            })
            appendLine("👀 Last motion: $mins")
            append("💾 ${s.optInt("phoneFiles")} clip(s) waiting on the phone")
        }
    }

    fun safeName(): String = settings.str("cameraName").replace(Regex("[\\\\/:*?\"<>|]"), "").trim().ifEmpty { "Camera 1" }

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
            put("hiRes", hiRes)
            put("secondsSinceFrame", if (lastImageAt == 0L) -1 else (SystemClock.elapsedRealtime() - lastImageAt) / 1000)
            put("cameraRestarts", watchdogRestarts)
            put("error", cameraError ?: JSONObject.NULL)
            put("lens", settings.str("lens"))
            put("orientation", settings.str("orientation"))
            put("rotation", surfaceToDegrees(effectiveRotation()))
            put("torch", torchOn)
            zoomInfo().let { (z, min, max) -> put("zoom", z.toDouble()); put("minZoom", min.toDouble()); put("maxZoom", max.toDouble()) }
            put("hasFlash", camera?.cameraInfo?.hasFlashUnit() ?: false)
            put("canRecord", videoCapture != null)
            put("recording", recording != null)
            put("recordMode", settings.str("recordMode"))
            put("manualRecordSecondsLeft", ((manualRecordUntil - now) / 1000).coerceAtLeast(0))
            put("motionNow", lastMotionAt > 0 && now - lastMotionAt < 3000)
            put("motionScore", motion.lastScore)
            put("secondsSinceMotion", if (lastMotionAt == 0L) -1 else (now - lastMotionAt) / 1000)
            put("viewers", FrameHub.totalClients)
            put("addresses", JSONArray(NetUtil.addresses()))
            put("port", PORT)
            put("battery", level)
            put("charging", plugged)
            put("temperature", temp)
            put("heatLevel", heatLevel)
            put("secureMode", settings.bool("secureMode"))
            put("voiceEnabled", settings.bool("voiceEnabled"))
            put("voiceConnected", voice.isConnected)
            put("voiceState", voice.state)
            put("voiceMuted", voice.muted)
            put("orbBlocked", OrbActivity.blockReason(this@CameraService, settings) ?: "")
            put("webhookResult", notifier.lastResult)
            put("phoneFiles", files.size)
            put("phoneBytes", files.sumOf { it.length() })
            put("freeBytes", stat.availableBytes)
            put("nasEnabled", settings.bool("nasEnabled"))
            put("nasWaiting", uploader.pending().size)
            put("nasUploading", uploader.currentFile ?: JSONObject.NULL)
            put("nasUploaded", uploader.uploadedCount)
            put("nasError", uploader.lastError ?: JSONObject.NULL)
            put("build", updater.currentBuild)
            put("latestBuild", updater.latestBuild)
            put("updateAvailable", updater.updateAvailable)
            put("updateState", updater.state)
            put("deviceOwner", Updater.isDeviceOwner(this@CameraService))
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
