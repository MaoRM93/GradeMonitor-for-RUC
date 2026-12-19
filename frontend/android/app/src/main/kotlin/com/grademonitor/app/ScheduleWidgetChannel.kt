package com.grademonitor.app

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

object ScheduleWidgetChannel {
    const val CHANNEL_NAME = "com.grademonitor.app/schedule_widget"

    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeChannel: MethodChannel? = null
    private var pendingDeepLink: Map<String, Any?>? = null

    fun attach(context: Context, engine: FlutterEngine, initialIntent: Intent? = null, background: Boolean = false) {
        val appContext = context.applicationContext
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        if (!background) activeChannel = channel

        if (initialIntent != null) {
            extractDeepLink(initialIntent)?.let { pendingDeepLink = it }
        }

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPinWidget" -> {
                    val requested = try {
                        if (android.os.Build.VERSION.SDK_INT >= 26) {
                            val manager = android.appwidget.AppWidgetManager.getInstance(appContext)
                            manager.isRequestPinAppWidgetSupported && manager.requestPinAppWidget(
                                android.content.ComponentName(appContext, ScheduleWidgetProvider::class.java),
                                null, null
                            )
                        } else false
                    } catch (_: RuntimeException) {
                        false
                    }
                    result.success(if (requested) "requested" else android.os.Build.MANUFACTURER.lowercase(java.util.Locale.ROOT))
                }
                "updateWidgetSnapshot" -> {
                    val json = extractSnapshotJson(call)
                    if (json == null) {
                        result.error("INVALID_ARGS", "Expected snapshot JSON string or map", null)
                    } else {
                        ScheduleWidgetSnapshotStore.writeSnapshotJson(appContext, json)
                        ScheduleWidgetProvider.updateAllWidgets(appContext)
                        result.success(true)
                    }
                }

                "clearWidgetSnapshot" -> {
                    ScheduleWidgetSnapshotStore.clearSnapshot(appContext)
                    ScheduleWidgetProvider.updateAllWidgets(appContext)
                    result.success(true)
                }

                "claimPendingReminder" -> {
                    val id = call.argument<String>("id").orEmpty()
                    val trigger = call.argument<Number>("trigger")?.toLong() ?: 0L
                    result.success(ScheduleReminderReceiver.claimPending(appContext, id, trigger))
                }
                "scheduleNativeReminders" -> {
                    val reminders = extractReminders(call)
                    result.success(ScheduleReminderReceiver.scheduleReminders(appContext, reminders))
                }

                "cancelAllScheduleReminders" -> {
                    ScheduleReminderReceiver.cancelAllReminders(appContext)
                    result.success(true)
                }

                "getInitialDeepLink" -> {
                    val payload = pendingDeepLink
                    pendingDeepLink = null
                    result.success(payload)
                }

                else -> result.notImplemented()
            }
        }
    }

    fun handleNewIntent(intent: Intent?) {
        val payload = extractDeepLink(intent) ?: return
        val channel = activeChannel
        if (channel != null) {
            mainHandler.post {
                channel.invokeMethod("onDeepLink", payload)
            }
        } else {
            pendingDeepLink = payload
        }
    }

    fun dispose() {
        activeChannel?.setMethodCallHandler(null)
        activeChannel = null
    }

    private fun extractDeepLink(intent: Intent?): Map<String, Any?>? {
        if (intent == null || !intent.hasExtra("route")) return null
        val route = intent.getStringExtra("route")?.takeIf { it.isNotBlank() } ?: return null
        val map = HashMap<String, Any?>()
        map["route"] = route
        intent.getStringExtra("id")?.takeIf { it.isNotBlank() }?.let { map["id"] = it }
        intent.getStringExtra("instanceId")?.takeIf { it.isNotBlank() }?.let { map["instanceId"] = it }
        intent.getStringExtra("dateIso")?.takeIf { it.isNotBlank() }?.let { map["dateIso"] = it }
        if (intent.hasExtra("teachingWeek")) {
            map["teachingWeek"] = intent.getIntExtra("teachingWeek", 0)
        }
        return map
    }

    private fun extractSnapshotJson(call: MethodCall): String? {
        val args = call.arguments ?: return null
        return when (args) {
            is String -> args
            is Map<*, *> -> {
                val explicitJson = (args["json"] as? String) ?: (args["snapshot"] as? String)
                explicitJson ?: JSONObject(args).toString()
            }
            else -> null
        }
    }

    private fun extractReminders(call: MethodCall): List<ScheduleReminderPayload> {
        val rawList: List<*>? = when (val args = call.arguments) {
            is List<*> -> args
            is Map<*, *> -> args["reminders"] as? List<*>
            is String -> {
                return try {
                    val arr = JSONArray(args)
                    (0 until arr.length()).mapNotNull { i ->
                        arr.optJSONObject(i)?.let { parseReminderFromJson(it) }
                    }
                } catch (_: Exception) {
                    emptyList()
                }
            }
            else -> null
        }

        if (rawList == null) return emptyList()
        return rawList.mapNotNull { entry ->
            val map = entry as? Map<*, *> ?: return@mapNotNull null
            parseReminderFromMap(map)
        }
    }

    private fun parseReminderFromMap(map: Map<*, *>): ScheduleReminderPayload? {
        val id = ((map["instanceId"] as? String) ?: (map["id"] as? String))
            ?.takeIf { it.isNotBlank() } ?: return null
        val triggerRaw = map["scheduledAtUtcMs"] ?: map["triggerAtUtcMs"] ?: map["triggerUtcMs"] ?: map["fireAtMs"]
        val triggerAtUtcMs = (triggerRaw as? Number)?.toLong() ?: return null
        val rawNotifId = (map["notificationId"] as? Number)?.toInt()
        val notificationId = if (rawNotifId != null && rawNotifId in 30000..49999) {
            rawNotifId
        } else {
            ScheduleReminderReceiver.computeNotificationId(id)
        }
        val title = (map["title"] as? String).orEmpty().ifBlank { "日程提醒" }
        val body = (map["body"] as? String) ?: (map["content"] as? String) ?: ""
        val route = (map["route"] as? String).orEmpty().ifBlank { "timetable" }
        val eventId = (map["eventId"] as? String) ?: (map["itemId"] as? String) ?: id
        val dateIso = (map["dateIso"] as? String).orEmpty()
        val teachingWeek = (map["teachingWeek"] as? Number)?.toInt() ?: 0

        return ScheduleReminderPayload(
            id = id,
            notificationId = notificationId,
            title = title,
            body = body,
            triggerAtUtcMs = triggerAtUtcMs,
            route = route,
            eventId = eventId,
            dateIso = dateIso,
            teachingWeek = teachingWeek
        )
    }

    private fun parseReminderFromJson(obj: JSONObject): ScheduleReminderPayload? {
        val id = obj.optString("id", "").takeIf { it.isNotBlank() } ?: return null
        val triggerAtUtcMs = when {
            obj.has("triggerAtUtcMs") -> obj.optLong("triggerAtUtcMs", 0L)
            obj.has("triggerUtcMs") -> obj.optLong("triggerUtcMs", 0L)
            else -> obj.optLong("fireAtMs", 0L)
        }
        if (triggerAtUtcMs <= 0L) return null
        val rawNotifId = if (obj.has("notificationId")) obj.optInt("notificationId", -1) else -1
        val notificationId = if (rawNotifId in 30000..49999) {
            rawNotifId
        } else {
            ScheduleReminderReceiver.computeNotificationId(id)
        }
        return ScheduleReminderPayload(
            id = id,
            notificationId = notificationId,
            title = obj.optString("title", "").ifBlank { "日程提醒" },
            body = obj.optString("body", obj.optString("content", "")),
            triggerAtUtcMs = triggerAtUtcMs,
            route = obj.optString("route", "timetable").ifBlank { "timetable" },
            eventId = obj.optString("eventId", obj.optString("itemId", id)),
            dateIso = obj.optString("dateIso", ""),
            teachingWeek = obj.optInt("teachingWeek", 0)
        )
    }
}
