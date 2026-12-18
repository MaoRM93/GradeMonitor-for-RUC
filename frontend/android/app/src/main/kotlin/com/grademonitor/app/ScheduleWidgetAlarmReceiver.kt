package com.grademonitor.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

class ScheduleWidgetAlarmReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == ACTION_WIDGET_REFRESH ||
            action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == Intent.ACTION_TIME_CHANGED ||
            action == Intent.ACTION_TIMEZONE_CHANGED
        ) {
            ScheduleWidgetProvider.updateAllWidgets(context)
        }
    }

    companion object {
        const val ACTION_WIDGET_REFRESH = "com.grademonitor.app.ACTION_SCHEDULE_WIDGET_REFRESH"
        private const val REQUEST_CODE_REFRESH = 2001

        private fun createPendingIntent(context: Context): PendingIntent {
            val intent = Intent(context, ScheduleWidgetAlarmReceiver::class.java).apply {
                action = ACTION_WIDGET_REFRESH
            }
            return PendingIntent.getBroadcast(
                context.applicationContext,
                REQUEST_CODE_REFRESH,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        internal fun scheduleNextRefresh(context: Context, state: ScheduleWidgetState) {
            val appContext = context.applicationContext
            if (ScheduleWidgetProvider.getWidgetIds(appContext).isEmpty()) {
                cancelRefresh(appContext)
                return
            }

            val now = System.currentTimeMillis()
            val nextMidnight = ScheduleWidgetSnapshotStore.nextBeijingMidnightUtcMs(now)
            val earliestEnd = state.earliestEndUtcMs?.takeIf { it > now }
            val triggerAt = maxOf(
                if (earliestEnd != null) minOf(earliestEnd, nextMidnight) else nextMidnight,
                now + 1_000L
            )

            val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val pi = createPendingIntent(appContext)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && alarmManager.canScheduleExactAlarms()) {
                alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pi)
            } else {
                alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pi)
            }
        }

        fun cancelRefresh(context: Context) {
            val appContext = context.applicationContext
            val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val pi = createPendingIntent(appContext)
            alarmManager.cancel(pi)
            pi.cancel()
        }
    }
}
