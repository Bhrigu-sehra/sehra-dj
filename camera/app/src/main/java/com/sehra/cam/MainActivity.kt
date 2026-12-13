package com.sehra.cam

import android.Manifest
import android.annotation.SuppressLint
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings as AndroidSettings
import android.view.View
import android.widget.Button
import android.widget.ImageView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat

/**
 * The phone screen is only for the one-time setup (done with a mouse, since the touchscreen is dead).
 * After that everything is controlled from the PC dashboard.
 */
class MainActivity : AppCompatActivity() {

    companion object {
        const val EXTRA_AUTO = "auto"
    }

    private val main = Handler(Looper.getMainLooper())
    private lateinit var preview: ImageView
    private lateinit var address: TextView
    private lateinit var state: TextView
    private lateinit var btnPerms: Button
    private lateinit var btnBoot: Button
    private lateinit var btnBattery: Button
    private lateinit var btnMiui: Button
    @Volatile private var visible = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)
        preview = findViewById(R.id.preview)
        address = findViewById(R.id.address)
        state = findViewById(R.id.state)
        btnPerms = findViewById(R.id.btnPerms)
        btnBoot = findViewById(R.id.btnBoot)
        btnBattery = findViewById(R.id.btnBattery)
        btnMiui = findViewById(R.id.btnMiui)

        btnPerms.setOnClickListener { askPermissions() }
        btnBoot.setOnClickListener {
            startActivity(Intent(AndroidSettings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }
        btnBattery.setOnClickListener { askBattery() }
        btnMiui.setOnClickListener { openMiuiAutostart() }
        findViewById<Button>(R.id.btnHide).setOnClickListener { moveTaskToBack(true) }

        if (hasCamera()) CameraService.start(this) else askPermissions()
        if (intent.getBooleanExtra(EXTRA_AUTO, false)) {
            // Opened automatically after boot: let the camera start, then get out of the way.
            main.postDelayed({ moveTaskToBack(true) }, 6000)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra(EXTRA_AUTO, false)) main.postDelayed({ moveTaskToBack(true) }, 6000)
    }

    override fun onResume() {
        super.onResume()
        visible = true
        if (hasCamera()) CameraService.start(this)
        updateUi()
        startPreview()
    }

    override fun onPause() {
        visible = false
        main.removeCallbacksAndMessages(null)
        super.onPause()
    }

    private fun hasCamera() = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    private fun hasMic() = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun askPermissions() {
        val list = mutableListOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= 33) list += Manifest.permission.POST_NOTIFICATIONS
        ActivityCompat.requestPermissions(this, list.toTypedArray(), 1)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (hasCamera()) {
            CameraService.start(this)
            CameraService.instance?.bindCamera()
        }
        updateUi()
    }

    @SuppressLint("BatteryLife")
    private fun askBattery() {
        try {
            startActivity(Intent(AndroidSettings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
        } catch (_: Exception) {
            startActivity(Intent(AndroidSettings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }

    private fun openMiuiAutostart() {
        val tries = listOf(
            Intent().setClassName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            Intent("miui.intent.action.APP_PERM_EDITOR").setClassName("com.miui.securitycenter", "com.miui.permcenter.permissions.PermissionsEditorActivity").putExtra("extra_pkgname", packageName),
            Intent(AndroidSettings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")),
        )
        for (i in tries) {
            try {
                startActivity(i)
                return
            } catch (_: Exception) {
            }
        }
    }

    private fun updateUi() {
        val ips = NetUtil.addresses()
        address.text = if (ips.isEmpty()) "Connect the phone to Wi-Fi" else ips.joinToString("\n") { "http://$it:${CameraService.PORT}" }
        val pm = getSystemService(PowerManager::class.java)
        val camOk = hasCamera() && hasMic()
        val bootOk = AndroidSettings.canDrawOverlays(this)
        val batteryOk = pm.isIgnoringBatteryOptimizations(packageName)
        btnPerms.text = if (camOk) "✓ Camera and microphone allowed" else "1. Allow camera and microphone"
        btnBoot.text = if (bootOk) "✓ Can start after a restart" else "2. Allow start after restart (Display over other apps)"
        btnBattery.text = if (batteryOk) "✓ Battery: not restricted" else "3. Don't let Android stop it (battery)"
        btnMiui.text = "4. MIUI: turn on Autostart for Sehra Cam"
        btnPerms.isEnabled = !camOk
        btnBoot.isEnabled = !bootOk
        btnBattery.isEnabled = !batteryOk
        val svc = CameraService.instance
        state.text = when {
            !hasCamera() -> "Waiting for camera permission"
            svc == null -> "Starting…"
            svc.cameraError != null -> svc.cameraError
            svc.paused -> "Paused from the dashboard"
            else -> "Running. Open the address above on your PC. You can leave this screen."
        }
    }

    private fun startPreview() {
        Thread {
            var seq = -1L
            var lastUi = 0L
            while (visible) {
                FrameHub.stamped.lastWanted = System.currentTimeMillis()
                val f = FrameHub.stamped.waitNext(seq, 2000) ?: run {
                    main.post { if (visible) updateUi() }
                    null
                } ?: continue
                seq = f.first
                val now = System.currentTimeMillis()
                if (now - lastUi < 200) continue
                lastUi = now
                val bmp = BitmapFactory.decodeByteArray(f.second, 0, f.second.size) ?: continue
                main.post {
                    if (visible) {
                        preview.setImageBitmap(bmp)
                        preview.visibility = View.VISIBLE
                        updateUi()
                    }
                }
            }
        }.start()
    }
}
