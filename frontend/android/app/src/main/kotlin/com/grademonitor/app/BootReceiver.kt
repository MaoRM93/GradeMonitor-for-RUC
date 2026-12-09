package com.grademonitor.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 设备重启或应用更新安装后自动恢复 WorkManager 后台监测调度。
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) {
            return
        }
        val prefs = context.getSharedPreferences(AndroidPlatformBridge.PREFS_NAME, Context.MODE_PRIVATE)
        val enabled = prefs.getBoolean(AndroidPlatformBridge.KEY_BG_ENABLED, false)
        if (!enabled) return

        val intervalMinutes = prefs.getLong(AndroidPlatformBridge.KEY_BG_INTERVAL_MIN, 15L)
        GradeMonitorWorker.schedulePeriodic(context, intervalMinutes)
        GradeMonitorWorker.enqueueImmediateCheck(context)
    }
}
