package com.grademonitor.app

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject

data class ScheduleReminderPayload(
    val id: String,
    val notificationId: Int,
    val title: String,
    val body: String,
    val triggerAtUtcMs: Long,
    val route: String,
    val eventId: String,
    val dateIso: String,
    val teachingWeek: Int
)

class ScheduleReminderReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        when (action) {
            ACTION_SHOW_REMINDER -> handleShowReminder(context, intent)
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED -> restoreReminders(context)
        }
    }

    private fun handleShowReminder(context: Context, intent: Intent) {
        val id = intent.getStringExtra(EXTRA_ID) ?: return
        val notificationId = normalizeNotificationId(
            intent.getIntExtra(EXTRA_NOTIFICATION_ID, computeNotificationId(id)),
            id
        )
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty().ifBlank { "日程提醒" }
        val body = intent.getStringExtra(EXTRA_BODY).orEmpty()
        val route = intent.getStringExtra(EXTRA_ROUTE).orEmpty().ifBlank { "timetable" }
        val eventId = intent.getStringExtra(EXTRA_EVENT_ID).orEmpty().ifBlank { id }
        val dateIso = intent.getStringExtra(EXTRA_DATE_ISO).orEmpty()
        val teachingWeek = intent.getIntExtra(EXTRA_TEACHING_WEEK, 0)

        removeStoredReminder(context, id)
        ensureChannel(context)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }

        val launchIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("route", route)
            putExtra("id", eventId)
            putExtra("instanceId", id)
            putExtra("dateIso", dateIso)
            putExtra("teachingWeek", teachingWeek)
            putExtra("fromReminder", true)
        }
        val contentPendingIntent = PendingIntent.getActivity(
            context,
            notificationId,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setAutoCancel(true)
            .setContentIntent(contentPendingIntent)

        try {
            NotificationManagerCompat.from(context).notify(notificationId, builder.build())
        } catch (_: SecurityException) {
            // Permission revoked at runtime
        }
    }

    companion object {
        const val CHANNEL_ID = "grademonitor_schedule_reminders"
        private const val CHANNEL_NAME = "日程提醒"
        private const val PREFS_NAME = "grademonitor_schedule_reminders"
        private const val KEY_REMINDERS_JSON = "scheduled_reminders_json"
        private const val ACTION_SHOW_REMINDER = "com.grademonitor.app.ACTION_SHOW_SCHEDULE_REMINDER"

        private const val NOTIFICATION_ID_MIN = 30000
        private const val NOTIFICATION_ID_SPAN = 20000 // 30000..49999

        private const val EXTRA_ID = "reminder_id"
        private const val EXTRA_NOTIFICATION_ID = "reminder_notification_id"
        private const val EXTRA_TITLE = "reminder_title"
        private const val EXTRA_BODY = "reminder_body"
        private const val EXTRA_ROUTE = "reminder_route"
        private const val EXTRA_EVENT_ID = "reminder_event_id"
        private const val EXTRA_DATE_ISO = "reminder_date_iso"
        private const val EXTRA_TEACHING_WEEK = "reminder_teaching_week"

        fun computeNotificationId(id: String): Int {
            val positiveHash = id.hashCode() and 0x7FFFFFFF
            return NOTIFICATION_ID_MIN + (positiveHash % NOTIFICATION_ID_SPAN)
        }

        private fun normalizeNotificationId(candidate: Int, fallbackId: String): Int {
            return if (candidate in NOTIFICATION_ID_MIN until (NOTIFICATION_ID_MIN + NOTIFICATION_ID_SPAN)) {
                candidate
            } else {
                computeNotificationId(fallbackId)
            }
        }

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            val existing = manager.getNotificationChannel(CHANNEL_ID)
            if (existing != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "课程与日程开始前提醒"
                enableVibration(true)
            }
            manager.createNotificationChannel(channel)
        }

        fun scheduleReminders(context: Context, reminders: List<ScheduleReminderPayload>): Int {
            val appContext = context.applicationContext
            cancelAllReminders(appContext)

            val now = System.currentTimeMillis()
            val future = reminders.filter { it.triggerAtUtcMs > now && it.id.isNotBlank() }
            saveStoredReminders(appContext, future)
            ensureChannel(appContext)

            val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return 0
            for (item in future) {
                scheduleSingleAlarm(appContext, alarmManager, item)
            }
            return future.size
        }

        fun cancelAllReminders(context: Context) {
            val appContext = context.applicationContext
            val existing = loadStoredReminders(appContext)
            val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            if (alarmManager != null) {
                for (item in existing) {
                    val pi = createPendingIntent(appContext, item, PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE)
                    if (pi != null) {
                        alarmManager.cancel(pi)
                        pi.cancel()
                    }
                }
            }
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .remove(KEY_REMINDERS_JSON)
                .apply()
        }

        fun restoreReminders(context: Context) {
            val appContext = context.applicationContext
            val now = System.currentTimeMillis()
            val future = loadStoredReminders(appContext).filter { it.triggerAtUtcMs > now }
            saveStoredReminders(appContext, future)
            if (future.isEmpty()) return

            ensureChannel(appContext)
            val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            for (item in future) {
                scheduleSingleAlarm(appContext, alarmManager, item)
            }
        }

        private fun scheduleSingleAlarm(
            context: Context,
            alarmManager: AlarmManager,
            item: ScheduleReminderPayload
        ) {
            val pi = createPendingIntent(
                context,
                item,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            ) ?: return

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && alarmManager.canScheduleExactAlarms()) {
                alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, item.triggerAtUtcMs, pi)
            } else {
                alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, item.triggerAtUtcMs, pi)
            }
        }

        private fun createPendingIntent(
            context: Context,
            item: ScheduleReminderPayload,
            flags: Int
        ): PendingIntent? {
            val intent = Intent(context, ScheduleReminderReceiver::class.java).apply {
                action = ACTION_SHOW_REMINDER
                putExtra(EXTRA_ID, item.id)
                putExtra(EXTRA_NOTIFICATION_ID, item.notificationId)
                putExtra(EXTRA_TITLE, item.title)
                putExtra(EXTRA_BODY, item.body)
                putExtra(EXTRA_ROUTE, item.route)
                putExtra(EXTRA_EVENT_ID, item.eventId)
                putExtra(EXTRA_DATE_ISO, item.dateIso)
                putExtra(EXTRA_TEACHING_WEEK, item.teachingWeek)
            }
            return PendingIntent.getBroadcast(
                context,
                item.notificationId,
                intent,
                flags
            )
        }

        private fun removeStoredReminder(context: Context, id: String) {
            val remaining = loadStoredReminders(context).filterNot { it.id == id }
            saveStoredReminders(context, remaining)
        }

        private fun loadStoredReminders(context: Context): List<ScheduleReminderPayload> {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(KEY_REMINDERS_JSON, null) ?: return emptyList()
            return try {
                val arr = JSONArray(raw)
                val list = ArrayList<ScheduleReminderPayload>(arr.length())
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    val id = obj.optString("id", "")
                    if (id.isBlank()) continue
                    list.add(
                        ScheduleReminderPayload(
                            id = id,
                            notificationId = normalizeNotificationId(
                                obj.optInt("notificationId", computeNotificationId(id)),
                                id
                            ),
                            title = obj.optString("title", ""),
                            body = obj.optString("body", ""),
                            triggerAtUtcMs = obj.optLong("triggerAtUtcMs", 0L),
                            route = obj.optString("route", "timetable"),
                            eventId = obj.optString("eventId", id),
                            dateIso = obj.optString("dateIso", ""),
                            teachingWeek = obj.optInt("teachingWeek", 0)
                        )
                    )
                }
                list
            } catch (_: Exception) {
                emptyList()
            }
        }

        private fun saveStoredReminders(context: Context, items: List<ScheduleReminderPayload>) {
            val arr = JSONArray()
            for (item in items) {
                val obj = JSONObject().apply {
                    put("id", item.id)
                    put("notificationId", item.notificationId)
                    put("title", item.title)
                    put("body", item.body)
                    put("triggerAtUtcMs", item.triggerAtUtcMs)
                    put("route", item.route)
                    put("eventId", item.eventId)
                    put("dateIso", item.dateIso)
                    put("teachingWeek", item.teachingWeek)
                }
                arr.put(obj)
            }
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_REMINDERS_JSON, arr.toString())
                .apply()
        }
    }
}
