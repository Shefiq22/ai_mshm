package com.aimherhealth.app

import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "ai_mshm/system"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "restartApp" -> {
                        result.success(null)
                        Handler(Looper.getMainLooper()).postDelayed({
                            val intent = packageManager.getLaunchIntentForPackage(packageName)
                            intent?.addFlags(
                                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                                    Intent.FLAG_ACTIVITY_NEW_TASK or
                                    Intent.FLAG_ACTIVITY_CLEAR_TASK
                            )
                            if (intent != null) startActivity(intent)
                            Runtime.getRuntime().exit(0)
                        }, 250)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
