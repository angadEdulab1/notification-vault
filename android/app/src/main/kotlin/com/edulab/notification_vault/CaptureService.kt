package com.edulab.notification_vault

import android.app.Notification
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import androidx.core.app.NotificationCompat
import java.util.concurrent.Executors

/** Saves notifications straight to the database. Needs neither the UI nor a Dart isolate. */
class CaptureService : NotificationListenerService() {

    override fun onListenerConnected() {
        connected = true
        instance = this
        ping()
        // Catch up on whatever happened while the service was not running.
        val active = try {
            activeNotifications?.toList() ?: return
        } catch (e: RuntimeException) {
            Log.w(TAG, "Could not read active notifications", e)
            return
        }
        worker.execute {
            active.sortedBy { it.postTime }.forEach { guarded { capture(it) } }
            guarded {
                VaultDb.get(this).markRemovedExcept(active.map { it.key }.toSet())
                VaultDb.get(this).applyRetention()
            }
            ping()
        }
    }

    override fun onListenerDisconnected() {
        connected = false
        instance = null
        ping()
    }

    override fun onDestroy() {
        connected = false
        instance = null
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) = worker.execute {
        guarded {
            if (capture(sbn)) ping()
            VaultDb.get(this).applyRetention()
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) = worker.execute {
        guarded { if (VaultDb.get(this).markRemoved(sbn.key)) ping() }
    }

    private fun capture(sbn: StatusBarNotification): Boolean {
        if (!isWanted(sbn)) return false
        val db = VaultDb.get(this)
        if (!db.isCaptured(sbn.packageName)) return false
        val entries = entriesOf(sbn)
        if (entries.isEmpty()) return false
        if (db.needsAppInfo(sbn.packageName)) {
            db.saveApp(sbn.packageName, AppInfo.label(this, sbn.packageName),
                AppInfo.icon(this, sbn.packageName))
        }
        return db.save(entries) > 0
    }

    private fun isWanted(sbn: StatusBarNotification): Boolean {
        val n = sbn.notification
        val skipFlags = Notification.FLAG_ONGOING_EVENT or
            Notification.FLAG_FOREGROUND_SERVICE or Notification.FLAG_GROUP_SUMMARY
        return sbn.packageName != packageName &&
            n.flags and skipFlags == 0 &&
            n.category != Notification.CATEGORY_TRANSPORT &&
            !n.extras.containsKey(Notification.EXTRA_MEDIA_SESSION)
    }

    private fun entriesOf(sbn: StatusBarNotification): List<Entry> {
        val n = sbn.notification
        val x = n.extras
        val title = x.str(Notification.EXTRA_TITLE) ?: x.str(Notification.EXTRA_TITLE_BIG)
        val base = Entry(
            pkg = sbn.packageName, key = sbn.key, title = title, text = null,
            subText = x.str(Notification.EXTRA_SUB_TEXT), postTime = sbn.postTime,
            whenTime = n.`when`, channelId = n.channelId, category = n.category,
        )

        val style = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        val self = style?.user?.name?.toString()
        // Instagram gives the phone owner's own account name as the title of every chat.
        val chat = style?.conversationTitle?.toString()
            ?.let { cleanChatTitle(sbn.packageName, it) }?.takeIf { it != self }
        val other = style?.messages?.lastOrNull { it.person?.name != null && it.person?.name?.toString() != self }
            ?.person?.name?.toString()
        val plainTitle = if (self == null) title else title?.removePrefix("$self: ")
        val chatTitle = chat
            ?: (if (style?.isGroupConversation == true) plainTitle ?: other else other ?: plainTitle)
        val messages = style?.let { it.historicMessages + it.messages }.orEmpty().mapNotNull { m ->
            val text = m.text?.toString()?.ifBlank { null }
                ?: m.dataMimeType?.let { "[$it]" } ?: return@mapNotNull null
            // No sender means it was written by the phone's owner (an inline reply).
            val sender = m.person?.name?.toString()?.takeIf { it != self } ?: "You"
            val sane = m.timestamp in sbn.postTime - 60 * VaultDb.DAY..sbn.postTime + VaultDb.DAY
            base.copy(
                title = chatTitle ?: sender, text = text, sender = sender, isMessage = true,
                // With both, the key belongs to one chat for good, whatever its title says.
                keyIsChat = sbn.tag != null && n.shortcutId != null,
                messageTime = m.timestamp, postTime = if (sane) m.timestamp else sbn.postTime,
            )
        }
        if (messages.isNotEmpty()) return messages

        val text = x.str(Notification.EXTRA_TEXT)
        val lines = x.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.filterNotNull()?.joinToString("\n")?.ifBlank { null }
        val big = (x.str(Notification.EXTRA_BIG_TEXT) ?: lines).takeIf { it != text }
        if (title == null && text == null && big == null) return emptyList()
        val progress = x.getInt(Notification.EXTRA_PROGRESS_MAX) > 0 ||
            x.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE)
        return listOf(base.copy(text = text, bigText = big, isProgress = progress))
    }

    /** WhatsApp puts a changing counter in group titles: "Family (3 messages)". */
    private fun cleanChatTitle(pkg: String, title: String): String? = (
        if (pkg.startsWith("com.whatsapp")) title.replace(COUNTER, "") else title
        ).ifBlank { null }

    private fun Bundle.str(name: String): String? =
        getCharSequence(name)?.toString()?.ifBlank { null }

    private inline fun guarded(block: () -> Unit) {
        try {
            block()
        } catch (t: Throwable) {
            // One odd notification must never stop the capture of the next one.
            Log.e(TAG, "Could not process a notification", t)
        }
    }

    companion object {
        private const val TAG = "NotificationVault"
        private val COUNTER = Regex("""\s\(\d+ (new )?messages?\)$""")

        /** One thread, so that posts and removals are handled in the order they happened. */
        private val worker = Executors.newSingleThreadExecutor()
        private val main = Handler(Looper.getMainLooper())

        @Volatile var connected = false
            private set

        /** Only while connected, which is the only time it can be asked anything. */
        private var instance: CaptureService? = null

        /** What a tap on the notification [key] would open; null once it is gone. */
        fun contentIntent(key: String): PendingIntent? = runCatching {
            instance?.getActiveNotifications(arrayOf(key))?.firstOrNull()
                ?.notification?.contentIntent
        }.getOrNull()

        /** Set by the UI while it is open; told that something changed. Main thread only. */
        var onChange: (() -> Unit)? = null

        private fun ping() {
            main.post { onChange?.invoke() }
        }

        fun component(context: Context) = ComponentName(context, CaptureService::class.java)
    }
}
