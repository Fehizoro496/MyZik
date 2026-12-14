package com.example.my_zik

import android.app.ActivityManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Extends AudioServiceActivity (instead of FlutterActivity) so tapping the
// media notification brings this activity back to the foreground.
class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AudioDecoderChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        // Background playback: whether the user restricted the app's battery
        // use (One UI kills restricted apps even while they play), and the app
        // settings page where only the user can lift it.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "my_zik/battery")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isBackgroundRestricted" -> {
                        val manager = getSystemService(ActivityManager::class.java)
                        result.success(
                            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                                manager.isBackgroundRestricted
                        )
                    }
                    "openAppSettings" -> {
                        // The engine outlives this activity (audio_service
                        // caches it), so don't start from a destroyed one.
                        applicationContext.startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", packageName, null),
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
