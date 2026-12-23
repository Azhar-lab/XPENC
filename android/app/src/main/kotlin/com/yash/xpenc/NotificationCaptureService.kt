package com.yash.xpenc

import android.app.Notification
import android.content.Context
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONObject
import java.io.File

/** SharedPreferences file and key holding the apps the user picked. */
internal const val NOTIF_PREFS = "xpenc_notification_capture"
internal const val NOTIF_PACKAGES = "packages"

/** The queue the listener appends to and Dart drains (one JSON per line). */
internal const val NOTIF_QUEUE = "notification_queue.jsonl"

/** The most lines kept in the queue; older ones are dropped. */
private const val QUEUE_CAP = 2000

/**
 * Fork: reads notifications from the apps the user picked (Settings →
 * Advanced Features → Notification capture), and only those.
 *
 * Each one is written to a small queue file in the app's own storage the
 * moment it arrives, so nothing is lost while the app is closed. The app
 * reads the queue on open and resume, parses each entry and puts it in the
 * Review Inbox. Notifications from every other app are ignored without
 * being read. Nothing is sent anywhere.
 */
class NotificationCaptureService : NotificationListenerService() {
    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val n = sbn ?: return
        val watched = getSharedPreferences(NOTIF_PREFS, Context.MODE_PRIVATE)
            .getStringSet(NOTIF_PACKAGES, emptySet()) ?: emptySet()
        if (n.packageName !in watched) return
        val notification = n.notification ?: return
        // A group summary repeats its children; progress/ongoing ones are
        // never transactions.
        if (notification.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        if (notification.flags and Notification.FLAG_ONGOING_EVENT != 0) return

        val extras = notification.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val big = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()
        val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.joinToString("\n") { it.toString() }
        val body = listOf(big ?: text, lines)
            .filter { !it.isNullOrBlank() }
            .joinToString("\n")
        if (body.isBlank() && title.isBlank()) return

        val label = try {
            val info = packageManager.getApplicationInfo(n.packageName, 0)
            packageManager.getApplicationLabel(info).toString()
        } catch (e: Exception) {
            n.packageName
        }

        val line = JSONObject()
            .put("package", n.packageName)
            .put("label", label)
            .put("title", title)
            .put("text", body)
            .put("postTime", n.postTime)
            .toString()
        append(this, line)
    }

    companion object {
        private val lock = Any()

        internal fun queueFile(context: Context) = File(context.filesDir, NOTIF_QUEUE)

        internal fun append(context: Context, line: String) = synchronized(lock) {
            val file = queueFile(context)
            file.appendText(line + "\n")
            val all = file.readLines()
            if (all.size > QUEUE_CAP) {
                file.writeText(all.takeLast(QUEUE_CAP).joinToString("\n") + "\n")
            }
        }

        internal fun read(context: Context): List<String> = synchronized(lock) {
            val file = queueFile(context)
            if (!file.exists()) emptyList() else file.readLines().filter { it.isNotBlank() }
        }

        /** Drops every entry posted at or before [upTo] (epoch millis). */
        internal fun clear(context: Context, upTo: Long) = synchronized(lock) {
            val file = queueFile(context)
            if (!file.exists()) return@synchronized
            val keep = file.readLines().filter { line ->
                line.isNotBlank() && try {
                    JSONObject(line).optLong("postTime", 0) > upTo
                } catch (e: Exception) {
                    false
                }
            }
            file.writeText(if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
        }
    }
}
