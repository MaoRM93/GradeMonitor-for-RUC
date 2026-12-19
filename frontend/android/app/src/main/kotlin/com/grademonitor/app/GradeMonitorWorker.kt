package com.grademonitor.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugins.GeneratedPluginRegistrant
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.TimeUnit

/**
 * WorkManager 后台周期兜底检查器。
 *
 * 当主进程被系统回收或设备重启后，通过无头 FlutterEngine 拉起 Dart 入口
 * `androidBackgroundMain` 执行单次成绩/排名检测并推送系统通知。
 * 若主界面监控循环当前正在进程内运行，则直接跳过以避免重复查询。
 */
class GradeMonitorWorker(
    appContext: Context,
    params: WorkerParameters
) : CoroutineWorker(appContext, params) {

    companion object {
        const val UNIQUE_PERIODIC_WORK = "grademonitor_periodic_check"
        const val UNIQUE_BOOT_WORK = "grademonitor_boot_check"
        private const val BACKGROUND_TIMEOUT_MS = 90_000L

        fun schedulePeriodic(context: Context, intervalMinutes: Long) {
            val minutes = intervalMinutes.coerceAtLeast(15L)
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = PeriodicWorkRequestBuilder<GradeMonitorWorker>(
                minutes,
                TimeUnit.MINUTES
            )
                .setConstraints(constraints)
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                UNIQUE_PERIODIC_WORK,
                ExistingPeriodicWorkPolicy.UPDATE,
                request
            )
        }

        fun enqueueImmediateCheck(context: Context) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = OneTimeWorkRequestBuilder<GradeMonitorWorker>()
                .setConstraints(constraints)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                UNIQUE_BOOT_WORK,
                ExistingWorkPolicy.KEEP,
                request
            )
        }

        fun cancelPeriodic(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(UNIQUE_PERIODIC_WORK)
            WorkManager.getInstance(context).cancelUniqueWork(UNIQUE_BOOT_WORK)
        }
    }

    override suspend fun doWork(): Result {
        // 如果主 UI 进程中的监控循环正在运行，直接让出，防止并发重复查询
        if (AndroidPlatformBridge.isUiMonitorRunning.get()) {
            return Result.success()
        }

        val completion = CompletableDeferred<Boolean>()
        var engine: FlutterEngine? = null

        try {
            withContext(Dispatchers.Main) {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(applicationContext)
                loader.ensureInitializationComplete(applicationContext, null)

                val bundlePath = loader.findAppBundlePath()
                val created = FlutterEngine(applicationContext)
                engine = created
                GeneratedPluginRegistrant.registerWith(created)
                ScheduleWidgetChannel.attach(applicationContext, created, background = true)
                AndroidPlatformBridge.attach(
                    context = applicationContext,
                    engine = created,
                    onBackgroundComplete = { success ->
                        if (!completion.isCompleted) {
                            completion.complete(success)
                        }
                    }
                )
                val entrypoint = DartExecutor.DartEntrypoint(bundlePath, "androidBackgroundMain")
                created.dartExecutor.executeDartEntrypoint(entrypoint)
            }

            withTimeoutOrNull(BACKGROUND_TIMEOUT_MS) {
                completion.await()
            }
            return Result.success()
        } catch (_: Exception) {
            return Result.retry()
        } finally {
            val toDestroy = engine
            if (toDestroy != null) {
                Handler(Looper.getMainLooper()).post {
                    try {
                        toDestroy.destroy()
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }
}
