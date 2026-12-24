package com.silarah.app

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.KeyEvent
import androidx.core.view.WindowCompat
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.UpdateAvailability
import com.silarah.calls.SilarahCallsPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val lifecycleChannel = "com.silarah.app/app_lifecycle"
    private val platformActionsChannel = "com.silarah.app/platform_actions"
    private val updates by lazy { AppUpdateManagerFactory.create(this) }

    // Only Google Play decides eligibility (including country and staged releases).
    // A check never starts the Play UI. A tap obtains a fresh, single-use offer.
    private fun playUpdate(requested: Int?, result: MethodChannel.Result) {
        if (packageName != "com.silarah.app" ||
            applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            result.success(null)
            return
        }
        updates.appUpdateInfo.addOnSuccessListener { info ->
            val code = when (info.updateAvailability()) {
                UpdateAvailability.UPDATE_AVAILABLE,
                UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS ->
                    info.availableVersionCode().takeIf { it > 0 }
                UpdateAvailability.UPDATE_NOT_AVAILABLE -> 0
                else -> null
            }
            if (requested == null) {
                result.success(code)
                return@addOnSuccessListener
            }
            if (isFinishing || isDestroyed || !hasWindowFocus() || requested <= 0 || requested != code ||
                !info.isUpdateTypeAllowed(AppUpdateType.IMMEDIATE)) {
                result.success(false)
                return@addOnSuccessListener
            }
            try {
                updates.startUpdateFlow(
                    info, this, AppUpdateOptions.newBuilder(AppUpdateType.IMMEDIATE).build()
                ).addOnSuccessListener { outcome ->
                    // Only an explicit Later in Silarah snoozes a version.
                    // Cancellation keeps the offer without opening a second UI.
                    when (outcome) {
                        Activity.RESULT_OK -> result.success(true)
                        Activity.RESULT_CANCELED -> result.success(null)
                        else -> result.success(false)
                    }
                }.addOnFailureListener { result.success(false) }
                 .addOnCanceledListener { result.success(null) }
            } catch (_: Exception) {
                result.success(false)
            }
        }.addOnFailureListener { result.success(null) }
         .addOnCanceledListener { result.success(null) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Flutter handles insets and icon brightness. Keep Android 7's opaque
        // navigation bar because it cannot display dark navigation icons.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowCompat.setDecorFitsSystemWindows(window, false)
        }
        createNotificationChannels()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Android 12 otherwise inserts its own icon fade between the
            // native surface and Flutter's reveal. Remove the system layer
            // atomically when Flutter reports its first composed frame.
            splashScreen.setOnExitAnimationListener { splashView ->
                splashView.remove()
            }
        }
    }

    // A volume key while a call rings silences the ring, like a phone call
    // (docs/voice_calling_spec.md 12.9); otherwise the key works as usual.
    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if ((keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) &&
            SilarahCallsPlugin.onVolumeKey(this)
        ) {
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (packageName == "com.silarah.app" || packageName == "com.silarah.app.staging") {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.silarah.app/family_print")
                .setMethodCallHandler { call, reply ->
                    val lines = call.arguments as? List<*>
                    if (call.method != "print" || lines == null || lines.size !in 3..13 ||
                        lines.size % 2 == 0 || lines.any { it !is String || it.length > 1200 }) {
                        reply.error("invalid", null, null)
                    } else {
                        try {
                            val manager = getSystemService(android.print.PrintManager::class.java)
                            manager.print("Silarah", FamilyPrint(this, lines.filterIsInstance<String>()),
                                android.print.PrintAttributes.Builder()
                                    .setMediaSize(android.print.PrintAttributes.MediaSize.ISO_A4).build())
                            reply.success(null)
                        } catch (_: Exception) { reply.error("print", null, null) }
                    }
                }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            lifecycleChannel,
        ).setMethodCallHandler { call, result ->
            if (call.method != "restartApp") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            if (launchIntent == null) {
                result.error(
                    "restart_unavailable",
                    "Silarah's launcher activity could not be resolved.",
                    null,
                )
                return@setMethodCallHandler
            }

            result.success(true)
            launchIntent.addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TASK or
                    Intent.FLAG_ACTIVITY_NO_ANIMATION,
            )
            startActivity(launchIntent)
            overridePendingTransition(0, 0)
            finishAffinity()
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            platformActionsChannel,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "availablePlayUpdate" -> playUpdate(null, result)
                "openPlayUpdate" -> playUpdate(call.argument<Int>("version") ?: 0, result)
                "openAppSettings" -> {
                    val intent = Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:$packageName"),
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(intent)
                    result.success(null)
                }
                "shareText" -> {
                    val text = call.argument<String>("text")
                    if (text.isNullOrBlank()) {
                        result.error("invalid_share", "Nothing to share.", null)
                        return@setMethodCallHandler
                    }
                    val sendIntent = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, text)
                        call.argument<String>("subject")?.let {
                            putExtra(Intent.EXTRA_SUBJECT, it)
                        }
                    }
                    // A null title lets Android provide the chooser heading in
                    // the device language instead of forcing an English label.
                    startActivity(Intent.createChooser(sendIntent, null))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val alerts = NotificationChannel(
            ALERTS_CHANNEL_ID,
            getString(R.string.notification_channel_alerts),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = getString(R.string.notification_channel_alerts_description)
            enableVibration(true)
        }
        val activity = NotificationChannel(
            ACTIVITY_CHANNEL_ID,
            getString(R.string.notification_channel_activity),
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = getString(R.string.notification_channel_activity_description)
        }
        // Call channels (incoming, missed, ongoing) belong to the call
        // module, packages/silarah_calls (CallNotifier).
        manager.createNotificationChannels(listOf(alerts, activity))
    }

    companion object {
        const val ALERTS_CHANNEL_ID = "silarah_alerts"
        const val ACTIVITY_CHANNEL_ID = "silarah_activity"
    }
}
