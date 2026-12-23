package com.yash.xpenc

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.service.notification.NotificationListenerService
import androidx.core.app.NotificationManagerCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

private const val NOTIFICATION_CAPTURE_CHANNEL = "xpenc/notification_capture"

/**
 * Fork: the Dart side of [NotificationCaptureService] —
 * `lib/features/message_capture/notification_source.dart`.
 */
class NotificationCaptureChannel(private val context: Context) {
    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, NOTIFICATION_CAPTURE_CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "accessGranted" -> result.success(
                        NotificationManagerCompat.getEnabledListenerPackages(context)
                            .contains(context.packageName),
                    )
                    "openAccessSettings" -> {
                        open(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(null)
                    }
                    "openBatterySettings" -> {
                        open(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                        result.success(null)
                    }
                    "launchableApps" -> result.success(launchableApps())
                    "setPackages" -> {
                        val packages = call.argument<List<String>>("packages").orEmpty()
                        context.getSharedPreferences(NOTIF_PREFS, Context.MODE_PRIVATE)
                            .edit()
                            .putStringSet(NOTIF_PACKAGES, packages.toSet())
                            .apply()
                        rebind()
                        result.success(null)
                    }
                    "readQueue" -> result.success(NotificationCaptureService.read(context))
                    "clearQueue" -> {
                        val upTo = (call.argument<Number>("upTo") ?: 0).toLong()
                        NotificationCaptureService.clear(context, upTo)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("notification_capture", e.message, null)
            }
        }
    }

    private fun open(intent: Intent) {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }

    /** Asks Android to reconnect the listener after the app list changes. */
    private fun rebind() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        try {
            NotificationListenerService.requestRebind(
                ComponentName(context, NotificationCaptureService::class.java),
            )
        } catch (e: Exception) {
            // Not granted yet: nothing to rebind.
        }
    }

    private fun launchableApps(): List<Map<String, String>> {
        val pm = context.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        @Suppress("DEPRECATION")
        val found = pm.queryIntentActivities(intent, 0)
        return found
            .map { it.activityInfo.packageName to it.loadLabel(pm).toString() }
            .filter { it.first != context.packageName }
            .distinctBy { it.first }
            .sortedBy { it.second.lowercase() }
            .map { mapOf("package" to it.first, "label" to it.second) }
    }
}
