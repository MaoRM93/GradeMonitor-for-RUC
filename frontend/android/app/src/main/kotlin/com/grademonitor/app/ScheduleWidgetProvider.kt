package com.grademonitor.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.File
import java.util.Calendar
import java.util.TimeZone
import kotlin.math.roundToInt

data class ScheduleWidgetItem(
    val instanceId: String,
    val id: String,
    val route: String,
    val title: String,
    val location: String,
    val teacher: String,
    val startTimeText: String,
    val endTimeText: String,
    val startUtcMs: Long,
    val endUtcMs: Long,
    val dateIso: String,
    val teachingWeek: Int,
    val isAllDay: Boolean
)

data class ScheduleWidgetTheme(
    val lightPrimaryArgb: Int?,
    val darkPrimaryArgb: Int?,
    val lightSurfaceArgb: Int?,
    val darkSurfaceArgb: Int?
)

data class ScheduleWidgetState(
    val status: String,
    val items: List<ScheduleWidgetItem>,
    val targetDateIso: String,
    val teachingWeek: Int,
    val dateWeekText: String,
    val weekdayText: String,
    val emptyMessage: String,
    val emptyRoute: String,
    val primaryColor: Int,
    val cardBackgroundColor: Int,
    val earliestEndUtcMs: Long?
)

internal object ScheduleWidgetSnapshotStore {
    private const val SNAPSHOT_FILE_NAME = "widget_snapshot.json"
    private val BEIJING_TZ: TimeZone = TimeZone.getTimeZone("Asia/Shanghai")

    fun snapshotFile(context: Context): File =
        File(context.applicationContext.filesDir, SNAPSHOT_FILE_NAME)

    fun writeSnapshotJson(context: Context, json: String) {
        val file = snapshotFile(context)
        val tmp = File(file.parentFile, "$SNAPSHOT_FILE_NAME.tmp")
        tmp.writeText(json, Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            file.writeText(json, Charsets.UTF_8)
            tmp.delete()
        }
    }

    fun clearSnapshot(context: Context) {
        val file = snapshotFile(context)
        if (file.exists()) {
            file.delete()
        }
    }

    fun loadState(context: Context, nowUtcMs: Long = System.currentTimeMillis()): ScheduleWidgetState {
        val isDark = isDarkMode(context)
        val defaultPrimary = ContextCompat.getColor(context, R.color.widget_primary)
        val defaultSurface = ContextCompat.getColor(context, R.color.widget_surface)

        val file = snapshotFile(context)
        if (!file.exists()) {
            val todayIso = formatBeijingDateIso(nowUtcMs)
            val (dateWeek, weekday) = formatHeaderParts(todayIso, 0, nowUtcMs)
            return ScheduleWidgetState(
                status = "logged_out",
                items = emptyList(),
                targetDateIso = todayIso,
                teachingWeek = 0,
                dateWeekText = dateWeek,
                weekdayText = weekday,
                emptyMessage = "点击登录",
                emptyRoute = "login",
                primaryColor = defaultPrimary,
                cardBackgroundColor = computeCardTintColor(defaultPrimary, defaultSurface, isDark),
                earliestEndUtcMs = null
            )
        }

        return try {
            val raw = file.readText(Charsets.UTF_8)
            val root = JSONObject(raw)
            val status = root.optString("status", "ready").ifBlank { "ready" }
            val topTeachingWeek = root.optInt("teachingWeek", 0)
            val topDateIso = root.optString("dateIso", "").trim()
            val theme = parseTheme(root.optJSONObject("theme"))

            val primaryColor = if (isDark) {
                theme.darkPrimaryArgb ?: defaultPrimary
            } else {
                theme.lightPrimaryArgb ?: defaultPrimary
            }
            val surfaceColor = if (isDark) {
                theme.darkSurfaceArgb ?: defaultSurface
            } else {
                theme.lightSurfaceArgb ?: defaultSurface
            }
            val cardBgColor = computeCardTintColor(primaryColor, surfaceColor, isDark)

            if (status != "ready") {
                val todayIso = topDateIso.ifBlank { formatBeijingDateIso(nowUtcMs) }
                val (dateWeek, weekday) = formatHeaderParts(todayIso, topTeachingWeek, nowUtcMs)
                val (msg, route) = when (status) {
                    "logged_out" -> "点击登录" to "login"
                    "unsynced" -> "点击同步课表" to "timetable"
                    "error" -> "点击重新同步" to "timetable"
                    else -> "暂无后续日程" to "timetable"
                }
                return ScheduleWidgetState(
                    status = status,
                    items = emptyList(),
                    targetDateIso = todayIso,
                    teachingWeek = topTeachingWeek,
                    dateWeekText = dateWeek,
                    weekdayText = weekday,
                    emptyMessage = msg,
                    emptyRoute = route,
                    primaryColor = primaryColor,
                    cardBackgroundColor = cardBgColor,
                    earliestEndUtcMs = null
                )
            }

            val array = root.optJSONArray("items") ?: root.optJSONArray("events")
            val parsed = ArrayList<ScheduleWidgetItem>()
            if (array != null) {
                for (i in 0 until array.length()) {
                    val obj = array.optJSONObject(i) ?: continue
                    val instanceId = obj.optString("instanceId", obj.optString("id", ""))
                    val id = obj.optString("sourceId", "").ifBlank { obj.optString("id", instanceId) }
                    val route = obj.optString("route", "").ifBlank { obj.optString("kind", "timetable") }.ifBlank { "timetable" }
                    val title = obj.optString("title", "").trim()
                    val location = obj.optString("location", "").trim()
                    val teacher = obj.optString("teacher", "").trim()
                    val startTimeText = obj.optString("startTimeText", "").trim()
                    val endTimeText = obj.optString("endTimeText", "").trim()
                    val startUtcMs = obj.optLong("startUtcMs", 0L)
                    val endUtcMs = obj.optLong("endUtcMs", 0L)
                    val dateIso = obj.optString("dateIso", "").trim()
                    val week = obj.optInt("teachingWeek", topTeachingWeek)
                    val isAllDay = obj.optBoolean("isAllDay", false)
                    if (endUtcMs > nowUtcMs && title.isNotEmpty()) {
                        parsed.add(
                            ScheduleWidgetItem(
                                instanceId = instanceId,
                                id = id,
                                route = route,
                                title = title,
                                location = location,
                                teacher = teacher,
                                startTimeText = startTimeText,
                                endTimeText = endTimeText,
                                startUtcMs = startUtcMs,
                                endUtcMs = endUtcMs,
                                dateIso = dateIso,
                                teachingWeek = week,
                                isAllDay = isAllDay
                            )
                        )
                    }
                }
            }

            val sorted = parsed.sortedWith(
                compareBy<ScheduleWidgetItem>({ it.startUtcMs }, { it.endUtcMs }, { it.instanceId })
            )

            if (sorted.isEmpty()) {
                val fallbackDateIso = topDateIso.ifBlank { formatBeijingDateIso(nowUtcMs) }
                val (dateWeek, weekday) = formatHeaderParts(fallbackDateIso, topTeachingWeek, nowUtcMs)
                return ScheduleWidgetState(
                    status = "ready",
                    items = emptyList(),
                    targetDateIso = fallbackDateIso,
                    teachingWeek = topTeachingWeek,
                    dateWeekText = dateWeek,
                    weekdayText = weekday,
                    emptyMessage = "今天似乎没有日程安排",
                    emptyRoute = "timetable",
                    primaryColor = primaryColor,
                    cardBackgroundColor = cardBgColor,
                    earliestEndUtcMs = null
                )
            }

            val first = sorted.first()
            val targetDateIso = first.dateIso.ifBlank { formatBeijingDateIso(first.startUtcMs) }
            val dayItems = sorted.filter {
                val itemDate = it.dateIso.ifBlank { formatBeijingDateIso(it.startUtcMs) }
                itemDate == targetDateIso
            }
            val displayWeek = first.teachingWeek.takeIf { it > 0 } ?: topTeachingWeek
            val (dateWeek, weekday) = formatHeaderParts(targetDateIso, displayWeek, first.startUtcMs)
            val earliestEnd = dayItems.minOfOrNull { it.endUtcMs }

            ScheduleWidgetState(
                status = "ready",
                items = dayItems,
                targetDateIso = targetDateIso,
                teachingWeek = displayWeek,
                dateWeekText = dateWeek,
                weekdayText = weekday,
                emptyMessage = "今天似乎没有日程安排",
                emptyRoute = "timetable",
                primaryColor = primaryColor,
                cardBackgroundColor = cardBgColor,
                earliestEndUtcMs = earliestEnd
            )
        } catch (_: Exception) {
            val todayIso = formatBeijingDateIso(nowUtcMs)
            val (dateWeek, weekday) = formatHeaderParts(todayIso, 0, nowUtcMs)
            ScheduleWidgetState(
                status = "error",
                items = emptyList(),
                targetDateIso = todayIso,
                teachingWeek = 0,
                dateWeekText = dateWeek,
                weekdayText = weekday,
                emptyMessage = "点击重新同步",
                emptyRoute = "timetable",
                primaryColor = defaultPrimary,
                cardBackgroundColor = computeCardTintColor(defaultPrimary, defaultSurface, isDark),
                earliestEndUtcMs = null
            )
        }
    }

    fun nextBeijingMidnightUtcMs(nowUtcMs: Long = System.currentTimeMillis()): Long {
        val cal = Calendar.getInstance(BEIJING_TZ).apply {
            timeInMillis = nowUtcMs
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            add(Calendar.DAY_OF_MONTH, 1)
        }
        return cal.timeInMillis
    }

    private fun parseTheme(obj: JSONObject?): ScheduleWidgetTheme {
        if (obj == null) {
            return ScheduleWidgetTheme(null, null, null, null)
        }
        return ScheduleWidgetTheme(
            lightPrimaryArgb = optColorInt(obj, "lightPrimaryArgb"),
            darkPrimaryArgb = optColorInt(obj, "darkPrimaryArgb"),
            lightSurfaceArgb = optColorInt(obj, "lightSurfaceArgb"),
            darkSurfaceArgb = optColorInt(obj, "darkSurfaceArgb")
        )
    }

    private fun optColorInt(obj: JSONObject, key: String): Int? {
        if (!obj.has(key) || obj.isNull(key)) return null
        val raw = obj.optLong(key, Long.MIN_VALUE)
        if (raw == Long.MIN_VALUE) return null
        return raw.toInt()
    }

    private fun isDarkMode(context: Context): Boolean {
        val nightMode = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        return nightMode == Configuration.UI_MODE_NIGHT_YES
    }

    private fun computeCardTintColor(primaryArgb: Int, surfaceArgb: Int, isDark: Boolean): Int {
        val alpha = if (isDark) 0.20f else 0.10f
        val inv = 1f - alpha
        val r = (Color.red(primaryArgb) * alpha + Color.red(surfaceArgb) * inv).roundToInt().coerceIn(0, 255)
        val g = (Color.green(primaryArgb) * alpha + Color.green(surfaceArgb) * inv).roundToInt().coerceIn(0, 255)
        val b = (Color.blue(primaryArgb) * alpha + Color.blue(surfaceArgb) * inv).roundToInt().coerceIn(0, 255)
        return Color.rgb(r, g, b)
    }

    private fun formatBeijingDateIso(utcMs: Long): String {
        val cal = Calendar.getInstance(BEIJING_TZ).apply {
            timeInMillis = if (utcMs > 0L) utcMs else System.currentTimeMillis()
        }
        val year = cal.get(Calendar.YEAR)
        val month = cal.get(Calendar.MONTH) + 1
        val day = cal.get(Calendar.DAY_OF_MONTH)
        return "%04d-%02d-%02d".format(year, month, day)
    }

    private fun formatHeaderParts(
        dateIso: String,
        teachingWeek: Int,
        fallbackUtcMs: Long
    ): Pair<String, String> {
        val cal = Calendar.getInstance(BEIJING_TZ)
        val parts = dateIso.split("-")
        if (parts.size == 3) {
            val y = parts[0].toIntOrNull()
            val m = parts[1].toIntOrNull()
            val d = parts[2].toIntOrNull()
            if (y != null && m != null && d != null) {
                cal.set(Calendar.YEAR, y)
                cal.set(Calendar.MONTH, m - 1)
                cal.set(Calendar.DAY_OF_MONTH, d)
                cal.set(Calendar.HOUR_OF_DAY, 12)
                cal.set(Calendar.MINUTE, 0)
                cal.set(Calendar.SECOND, 0)
                cal.set(Calendar.MILLISECOND, 0)
            } else {
                cal.timeInMillis = if (fallbackUtcMs > 0L) fallbackUtcMs else System.currentTimeMillis()
            }
        } else {
            cal.timeInMillis = if (fallbackUtcMs > 0L) fallbackUtcMs else System.currentTimeMillis()
        }

        val month = cal.get(Calendar.MONTH) + 1
        val day = cal.get(Calendar.DAY_OF_MONTH)
        val weekday = when (cal.get(Calendar.DAY_OF_WEEK)) {
            Calendar.MONDAY -> "星期一"
            Calendar.TUESDAY -> "星期二"
            Calendar.WEDNESDAY -> "星期三"
            Calendar.THURSDAY -> "星期四"
            Calendar.FRIDAY -> "星期五"
            Calendar.SATURDAY -> "星期六"
            else -> "星期日"
        }
        val dateWeek = if (teachingWeek in 17..18) {
            "${month}月${day}日  K${teachingWeek - 16}"
        } else if (teachingWeek > 0) {
            "${month}月${day}日  第${teachingWeek}周"
        } else {
            "${month}月${day}日"
        }
        return dateWeek to "  $weekday"
    }
}

class ScheduleWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        val state = ScheduleWidgetSnapshotStore.loadState(context)
        for (appWidgetId in appWidgetIds) {
            updateSingleWidget(context, appWidgetManager, appWidgetId, state)
        }
        appWidgetManager.notifyAppWidgetViewDataChanged(appWidgetIds, R.id.widget_list_view)
        ScheduleWidgetAlarmReceiver.scheduleNextRefresh(context, state)
    }

    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        ScheduleWidgetAlarmReceiver.cancelRefresh(context)
    }

    companion object {
        private const val REQUEST_CODE_LIST_TEMPLATE = 1001
        private const val REQUEST_CODE_HEADER = 1002
        private const val REQUEST_CODE_EMPTY = 1003

        fun getWidgetIds(context: Context): IntArray {
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, ScheduleWidgetProvider::class.java)
            return manager.getAppWidgetIds(component)
        }

        fun updateAllWidgets(context: Context) {
            val appContext = context.applicationContext
            val manager = AppWidgetManager.getInstance(appContext)
            val ids = getWidgetIds(appContext)
            if (ids.isEmpty()) {
                ScheduleWidgetAlarmReceiver.cancelRefresh(appContext)
                return
            }
            val state = ScheduleWidgetSnapshotStore.loadState(appContext)
            for (id in ids) {
                updateSingleWidget(appContext, manager, id, state)
            }
            manager.notifyAppWidgetViewDataChanged(ids, R.id.widget_list_view)
            ScheduleWidgetAlarmReceiver.scheduleNextRefresh(appContext, state)
        }

        private fun updateSingleWidget(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int,
            state: ScheduleWidgetState
        ) {
            val views = RemoteViews(context.packageName, R.layout.widget_schedule)

            // Header: "x月x日  第x周" + "  星期x"
            views.setTextViewText(R.id.widget_header_date_week, state.dateWeekText)
            views.setTextViewText(R.id.widget_header_weekday, state.weekdayText)
            views.setTextColor(R.id.widget_header_weekday, state.primaryColor)

            val headerIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra("route", "timetable")
                putExtra("dateIso", state.targetDateIso)
                putExtra("teachingWeek", state.teachingWeek)
                putExtra("fromWidget", true)
            }
            val headerPendingIntent = PendingIntent.getActivity(
                context,
                REQUEST_CODE_HEADER,
                headerIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_header_container, headerPendingIntent)

            // RemoteViewsService for ListView
            val serviceIntent = Intent(context, ScheduleWidgetService::class.java).apply {
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
                data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
            }
            views.setRemoteAdapter(R.id.widget_list_view, serviceIntent)
            views.setEmptyView(R.id.widget_list_view, R.id.widget_empty_view)

            // Item click template (MUTABLE required for fillInIntent on API 31+)
            val templateIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            val templatePendingIntent = PendingIntent.getActivity(
                context,
                REQUEST_CODE_LIST_TEMPLATE,
                templateIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            )
            views.setPendingIntentTemplate(R.id.widget_list_view, templatePendingIntent)

            // Empty view state & click
            views.setTextViewText(R.id.widget_empty_text, state.emptyMessage)
            val emptyIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra("route", state.emptyRoute)
                putExtra("dateIso", state.targetDateIso)
                putExtra("teachingWeek", state.teachingWeek)
                putExtra("fromWidget", true)
            }
            val emptyPendingIntent = PendingIntent.getActivity(
                context,
                REQUEST_CODE_EMPTY,
                emptyIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_empty_view, emptyPendingIntent)

            // Keep fallback page controls hidden by default
            views.setViewVisibility(R.id.widget_page_controls, View.GONE)

            appWidgetManager.updateAppWidget(appWidgetId, views)
        }
    }
}
