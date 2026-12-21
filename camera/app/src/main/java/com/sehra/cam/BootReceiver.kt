package com.sehra.cam

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Settings as AndroidSettings
import android.util.Log

/** Starts the camera when the phone turns on (or after the app is updated). */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!Settings(context).bool("autoStart")) return
        try {
            CameraService.start(context)
        } catch (e: Exception) {
            Log.w("BootReceiver", "service start failed", e)
        }
        // Android only lets a background service use the camera if the app was on screen when it
        // started. Opening the app briefly (allowed with "Display over other apps") guarantees that.
        if (AndroidSettings.canDrawOverlays(context)) {
            try {
                context.startActivity(
                    Intent(context, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        .putExtra(MainActivity.EXTRA_AUTO, true),
                )
            } catch (e: Exception) {
                Log.w("BootReceiver", "activity start failed", e)
            }
        }
    }
}
