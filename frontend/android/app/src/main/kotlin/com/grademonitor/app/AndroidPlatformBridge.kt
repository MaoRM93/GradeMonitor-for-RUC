package com.grademonitor.app

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.WallpaperManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.widget.Toast
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Android 原生能力桥接（`com.grademonitor.app/android_platform`）。
 *
 * 供前台 UI 引擎与无头后台 WorkManager 引擎共同挂载，提供：
 * - 应用私有目录路径
 * - Android Keystore AES-256-GCM 凭据/会话加密存储
 * - 忽略电池优化状态查询与系统引导
 * - 系统通知权限检测与系统通知设置跳转
 * - 国产 ROM 自启动 / 后台管理页面跳转
 * - 外部浏览器链接打开
 * - 前台保活服务与 WorkManager 后台监测调度
 */
object AndroidPlatformBridge {
    const val CHANNEL_NAME = "com.grademonitor.app/android_platform"
    const val PREFS_NAME = "grademonitor_bg"
    const val KEY_BG_ENABLED = "bg_monitor_enabled"
    const val KEY_BG_INTERVAL_MIN = "bg_interval_minutes"
    const val CHANNEL_GRADE_UPDATES = "grademonitor_grade_updates"
    const val CHANNEL_RANK_UPDATES = "grademonitor_rank_updates"
    private const val LEGACY_CHANNEL_ALERTS = "grademonitor_alerts"

    val isUiMonitorRunning = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeToast: Toast? = null

    fun attach(
        context: Context,
        engine: FlutterEngine,
        onBackgroundComplete: ((Boolean) -> Unit)? = null
    ) {
        val appContext = context.applicationContext
        val keystore = AndroidKeystoreStore(appContext)
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        ensureBannerNotificationChannels(appContext)

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppDataDir" -> {
                    result.success(appContext.filesDir.absolutePath)
                }

                "secureGetAll" -> {
                    result.success(keystore.readAll())
                }

                "secureGetOrCreateAcademicCacheKey" -> {
                    val allowCreate = call.argument<Boolean>("allowCreate") == true
                    result.success(keystore.getOrCreateAcademicCacheKey(allowCreate))
                }

                "securePut" -> {
                    val key = call.argument<String>("key") ?: ""
                    val value = call.argument<String>("value") ?: ""
                    result.success(keystore.put(key, value))
                }

                "secureDelete" -> {
                    val key = call.argument<String>("key") ?: ""
                    result.success(keystore.delete(key))
                }

                "secureClearAll" -> {
                    result.success(keystore.clearAll())
                }

                "isIgnoringBatteryOptimizations" -> {
                    result.success(isIgnoringBatteryOptimizations(appContext))
                }

                "requestIgnoreBatteryOptimizations" -> {
                    result.success(requestIgnoreBatteryOptimizations(context))
                }

                "openBatteryOptimizationSettings" -> {
                    result.success(openBatteryOptimizationSettings(context))
                }

                "openAppDetailsSettings" -> {
                    result.success(openAppDetailsSettings(context))
                }

                "openNotificationSettings" -> {
                    result.success(openNotificationSettings(context))
                }

                "openAutoStartSettings" -> {
                    result.success(openAutoStartSettings(context))
                }

                "areNotificationsEnabled" -> {
                    result.success(NotificationManagerCompat.from(appContext).areNotificationsEnabled())
                }

                "ensureBannerNotificationChannels" -> {
                    ensureBannerNotificationChannels(appContext)
                    result.success(true)
                }

                "getDynamicColorPalette" -> {
                    result.success(getDynamicColorPalette(appContext))
                }

                "showToast" -> {
                    val message = call.argument<String>("message") ?: ""
                    val longDuration = call.argument<Boolean>("long") ?: false
                    showNativeToast(appContext, message, longDuration)
                    result.success(true)
                }

                "getDeviceInfo" -> {
                    result.success(
                        mapOf(
                            "manufacturer" to (Build.MANUFACTURER ?: ""),
                            "brand" to (Build.BRAND ?: ""),
                            "model" to (Build.MODEL ?: ""),
                            "sdkInt" to Build.VERSION.SDK_INT
                        )
                    )
                }

                "openUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    result.success(openUrl(context, url))
                }

                "installApk" -> {
                    val path = call.argument<String>("path") ?: ""
                    result.success(installApk(context, appContext, path))
                }

                "verifyApkSignature" -> {
                    val path = call.argument<String>("path") ?: ""
                    result.success(verifyApkSignature(appContext, path))
                }

                "listBundledCurricula" -> {
                    result.success(listBundledCurricula(appContext))
                }

                "readBundledCurriculum" -> {
                    val grade = call.argument<String>("grade") ?: ""
                    result.success(readBundledCurriculum(appContext, grade))
                }

                "openPdfBytes" -> {
                    val fileName = call.argument<String>("fileName") ?: "curriculum.pdf"
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || bytes.isEmpty()) {
                        result.success(false)
                    } else {
                        result.success(openPdfBytes(context, appContext, fileName, bytes))
                    }
                }

                "clearTempCurricula" -> {
                    clearTempCurricula(appContext)
                    result.success(true)
                }

                "startForegroundKeepAlive" -> {
                    val title = call.argument<String>("title") ?: "GradeMonitor 守护进程"
                    val text = call.argument<String>("text") ?: "当前在08:00-23:00期间每60分钟左右检查一次"
                    result.success(MonitorForegroundService.start(appContext, title, text))
                }

                "stopForegroundKeepAlive" -> {
                    result.success(MonitorForegroundService.stop(appContext))
                }

                "isForegroundKeepAliveRunning" -> {
                    result.success(MonitorForegroundService.isRunning.get())
                }

                "scheduleBackgroundWork" -> {
                    val minutes = (call.argument<Number>("intervalMinutes")?.toLong() ?: 15L)
                        .coerceAtLeast(15L)
                    appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        .edit()
                        .putBoolean(KEY_BG_ENABLED, true)
                        .putLong(KEY_BG_INTERVAL_MIN, minutes)
                        .apply()
                    GradeMonitorWorker.schedulePeriodic(appContext, minutes)
                    result.success(true)
                }

                "cancelBackgroundWork" -> {
                    appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        .edit()
                        .putBoolean(KEY_BG_ENABLED, false)
                        .apply()
                    GradeMonitorWorker.cancelPeriodic(appContext)
                    result.success(true)
                }

                "setUiMonitorActive" -> {
                    val active = call.argument<Boolean>("active") ?: false
                    isUiMonitorRunning.set(active)
                    result.success(true)
                }

                "backgroundCheckComplete" -> {
                    val ok = call.argument<Boolean>("ok") ?: true
                    onBackgroundComplete?.invoke(ok)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun isIgnoringBatteryOptimizations(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return false
        return pm.isIgnoringBatteryOptimizations(context.packageName)
    }

    @SuppressLint("BatteryLife")
    private fun requestIgnoreBatteryOptimizations(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        if (isIgnoringBatteryOptimizations(context)) return true
        val directIntent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (tryStartActivity(context, directIntent)) {
            return true
        }
        return openBatteryOptimizationSettings(context)
    }

    private fun openBatteryOptimizationSettings(context: Context): Boolean {
        val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (tryStartActivity(context, intent)) return true
        return openAppDetailsSettings(context)
    }

    private fun openAppDetailsSettings(context: Context): Boolean {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return tryStartActivity(context, intent)
    }

    private fun openNotificationSettings(context: Context): Boolean {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:${context.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        }
        if (tryStartActivity(context, intent)) return true
        return openAppDetailsSettings(context)
    }

    private fun openAutoStartSettings(context: Context): Boolean {
        val candidates = listOf(
            // Xiaomi / Redmi / POCO (MIUI / HyperOS)
            ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            ComponentName("com.miui.securitycenter", "com.miui.powercenter.PowerSettings"),
            // Huawei / Honor (EMUI 8-11 / HarmonyOS 2-4 / MagicOS)
            ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"),
            ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.optimize.process.ProtectActivity"),
            ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.appcontrol.activity.StartupAppControlActivity"),
            ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            // OPPO / Realme / OnePlus (ColorOS / OxygenOS)
            ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
            ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity"),
            ComponentName("com.oplus.battery", "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity"),
            ComponentName("com.oneplus.security", "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity"),
            // vivo / iQOO (OriginOS / FuntouchOS)
            ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager"),
            ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"),
            ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
            // Samsung (One UI)
            ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity"),
            ComponentName("com.samsung.android.sm", "com.samsung.android.sm.battery.ui.BatteryActivity"),
            // Meizu (Flyme)
            ComponentName("com.meizu.safe", "com.meizu.safe.security.SHOW_APPSEC")
        )

        for (component in candidates) {
            val intent = Intent().apply {
                setComponent(component)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (tryStartActivity(context, intent)) {
                return true
            }
        }
        return openAppDetailsSettings(context)
    }

    private fun openUrl(context: Context, url: String): Boolean {
        if (url.isBlank()) return false
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return tryStartActivity(context, intent)
    }

    private fun installApk(context: Context, appContext: Context, apkPath: String): String {
        if (apkPath.isBlank()) return "failed"
        val apkFile = File(apkPath)
        if (!apkFile.exists() || !apkFile.isFile) return "failed"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !appContext.packageManager.canRequestPackageInstalls()
        ) {
            val permIntent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                data = Uri.parse("package:${appContext.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            tryStartActivity(context, permIntent)
            return "need_permission"
        }

        return try {
            val contentUri = FileProvider.getUriForFile(
                appContext,
                "${appContext.packageName}.fileprovider",
                apkFile
            )
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (tryStartActivity(context, installIntent)) "launched" else "failed"
        } catch (_: Exception) {
            "failed"
        }
    }

    /**
     * 安装前校验下载的 APK：
     * 1. 可被 Android PackageManager 完整解析（合法 APK 结构）
     * 2. packageName 必须严格等于当前应用包名（防跨包替换）
     * 3. 签名证书 SHA-256 必须与当前已安装应用的证书一致（防重签名篡改）
     * 4. versionCode 不低于当前已安装版本（防降级攻击）
     */
    @Suppress("DEPRECATION")
    private fun verifyApkSignature(appContext: Context, apkPath: String): Map<String, Any> {
        if (apkPath.isBlank()) {
            return mapOf("ok" to false, "reason" to "APK 路径为空")
        }
        val apkFile = File(apkPath)
        if (!apkFile.exists() || !apkFile.isFile) {
            return mapOf("ok" to false, "reason" to "APK 文件不存在")
        }
        return try {
            val pm = appContext.packageManager
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                PackageManager.GET_SIGNATURES
            }
            val archiveInfo: PackageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageArchiveInfo(
                    apkPath,
                    PackageManager.PackageInfoFlags.of(flags.toLong())
                )
            } else {
                pm.getPackageArchiveInfo(apkPath, flags)
            } ?: return mapOf("ok" to false, "reason" to "APK 文件损坏或签名信息无法解析")
            archiveInfo.applicationInfo?.apply {
                sourceDir = apkPath
                publicSourceDir = apkPath
            }

            if (archiveInfo.packageName != appContext.packageName) {
                return mapOf(
                    "ok" to false,
                    "reason" to "APK 包名不匹配（期望 ${appContext.packageName}，实际 ${archiveInfo.packageName}）"
                )
            }

            val installedInfo: PackageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(
                    appContext.packageName,
                    PackageManager.PackageInfoFlags.of(flags.toLong())
                )
            } else {
                pm.getPackageInfo(appContext.packageName, flags)
            }

            val archiveCerts = extractCertDigests(archiveInfo)
            val installedCerts = extractCertDigests(installedInfo)
            if (archiveCerts.isEmpty() || installedCerts.isEmpty()) {
                return mapOf("ok" to false, "reason" to "无法提取 APK 签名证书摘要")
            }
            if (archiveCerts != installedCerts) {
                return mapOf("ok" to false, "reason" to "APK 签名证书与当前应用不一致，已拒绝安装")
            }

            val archiveCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                archiveInfo.longVersionCode
            } else {
                archiveInfo.versionCode.toLong()
            }
            val installedCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                installedInfo.longVersionCode
            } else {
                installedInfo.versionCode.toLong()
            }
            if (archiveCode < installedCode) {
                return mapOf(
                    "ok" to false,
                    "reason" to "APK 版本号（$archiveCode）低于当前已安装版本（$installedCode），已拒绝降级安装"
                )
            }

            mapOf(
                "ok" to true,
                "reason" to "",
                "packageName" to archiveInfo.packageName,
                "versionName" to (archiveInfo.versionName ?: ""),
                "versionCode" to archiveCode,
                "certSha256" to archiveCerts.first()
            )
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "APK 校验异常：${e.message ?: e.javaClass.simpleName}")
        }
    }

    @Suppress("DEPRECATION")
    private fun extractCertDigests(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = info.signingInfo ?: return emptySet()
            if (signingInfo.hasMultipleSigners()) {
                signingInfo.apkContentsSigners
            } else {
                signingInfo.signingCertificateHistory
            }
        } else {
            info.signatures
        } ?: return emptySet()

        val md = MessageDigest.getInstance("SHA-256")
        val digests = HashSet<String>()
        for (sig in signatures) {
            val hash = md.digest(sig.toByteArray())
            val hex = hash.joinToString("") { "%02x".format(it) }
            digests.add(hex)
        }
        return digests
    }

    private fun listBundledCurricula(appContext: Context): List<String> {
        return try {
            val files = appContext.assets.list("curricula") ?: emptyArray()
            files.filter { it.endsWith(".pdf.enc") && it.length > 8 }
                .map { it.removeSuffix(".pdf.enc") }
                .sorted()
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun readBundledCurriculum(appContext: Context, grade: String): ByteArray? {
        if (!Regex("^[0-9A-Za-z_-]+$").matches(grade)) return null
        return try {
            appContext.assets.open("curricula/$grade.pdf.enc").use { it.readBytes() }
        } catch (_: Exception) {
            null
        }
    }

    private fun clearTempCurricula(appContext: Context) {
        try {
            appContext.cacheDir.listFiles { f ->
                f.isFile && f.name.startsWith("curriculum_") && f.name.endsWith(".pdf")
            }?.forEach { it.delete() }
        } catch (_: Exception) {
        }
    }

    private fun openPdfBytes(
        context: Context,
        appContext: Context,
        fileName: String,
        bytes: ByteArray
    ): Boolean {
        val safeName = fileName.replace(Regex("[^0-9A-Za-z._-]"), "_")
        return try {
            clearTempCurricula(appContext)
            val pdfFile = File(appContext.cacheDir, safeName)
            pdfFile.writeBytes(bytes)
            val contentUri = FileProvider.getUriForFile(
                appContext,
                "${appContext.packageName}.fileprovider",
                pdfFile
            )
            val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, "application/pdf")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (tryStartActivity(context, viewIntent)) {
                true
            } else {
                val chooser = Intent.createChooser(viewIntent, "选择应用查看培养方案").apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                tryStartActivity(context, chooser)
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun showNativeToast(appContext: Context, message: String, longDuration: Boolean) {
        if (message.isBlank()) return
        mainHandler.post {
            try {
                activeToast?.cancel()
                val duration = if (longDuration) Toast.LENGTH_LONG else Toast.LENGTH_SHORT
                val toast = Toast.makeText(appContext, message, duration)
                activeToast = toast
                toast.show()
            } catch (_: Exception) {
            }
        }
    }

    /**
     * 为“成绩更新”与“排名更新”注册高优先级横幅（Heads-up Banner）通知渠道。
     *
     * Android 8+ 及国产 ROM（ColorOS / HyperOS / OriginOS / HarmonyOS 等）仅对
     * IMPORTANCE_HIGH 且启用提示音/震动与锁屏可见性的渠道弹出顶部横幅。
     */
    fun ensureBannerNotificationChannels(appContext: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = appContext.getSystemService(NotificationManager::class.java) ?: return
        try {
            manager.deleteNotificationChannel(LEGACY_CHANNEL_ALERTS)
        } catch (_: Exception) {
        }

        val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        val audioAttrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val pattern = longArrayOf(0, 220, 120, 220)

        fun buildBannerChannel(id: String, name: String, desc: String): NotificationChannel {
            return NotificationChannel(id, name, NotificationManager.IMPORTANCE_HIGH).apply {
                description = desc
                enableLights(true)
                enableVibration(true)
                vibrationPattern = pattern
                setSound(soundUri, audioAttrs)
                setShowBadge(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
        }

        manager.createNotificationChannel(
            buildBannerChannel(
                CHANNEL_GRADE_UPDATES,
                "成绩更新",
                "检测到新出成绩或成绩变动时以顶部横幅弹出提醒"
            )
        )
        manager.createNotificationChannel(
            buildBannerChannel(
                CHANNEL_RANK_UPDATES,
                "排名更新",
                "检测到专业排名或班级排名变动时以顶部横幅弹出提醒"
            )
        )
    }

    /**
     * 读取 Android 系统动态取色色板：
     * - Android 12+ (API 31+)：读取系统 Material You (Monet) 的 tonal palette；
     * - Android 8.1–11 (API 27–30) 或不支持 Monet 的 ROM：通过 WallpaperManager 提取壁纸主色种子；
     * - Android 8.0 (API 26) 或系统未提供色板：返回 null，由 Flutter 端自动回退默认预设色。
     */
    private fun getDynamicColorPalette(context: Context): Map<String, Any>? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                fun c(resId: Int): Int = context.getColor(resId)
                return mapOf(
                    "source" to "monet",
                    "seed" to c(android.R.color.system_accent1_500),
                    "lightPrimary" to c(android.R.color.system_accent1_600),
                    "lightOnPrimary" to c(android.R.color.system_accent1_0),
                    "lightPrimaryContainer" to c(android.R.color.system_accent1_100),
                    "lightOnPrimaryContainer" to c(android.R.color.system_accent1_900),
                    "lightSecondary" to c(android.R.color.system_accent2_600),
                    "lightOnSecondary" to c(android.R.color.system_accent2_0),
                    "lightSecondaryContainer" to c(android.R.color.system_accent2_100),
                    "lightOnSecondaryContainer" to c(android.R.color.system_accent2_900),
                    "lightTertiary" to c(android.R.color.system_accent3_600),
                    "lightOnTertiary" to c(android.R.color.system_accent3_0),
                    "lightTertiaryContainer" to c(android.R.color.system_accent3_100),
                    "lightOnTertiaryContainer" to c(android.R.color.system_accent3_900),
                    "lightNeutral0" to c(android.R.color.system_neutral1_0),
                    "lightNeutral10" to c(android.R.color.system_neutral1_10),
                    "lightNeutral50" to c(android.R.color.system_neutral1_50),
                    "lightNeutral100" to c(android.R.color.system_neutral1_100),
                    "lightNeutral800" to c(android.R.color.system_neutral1_800),
                    "lightNeutral900" to c(android.R.color.system_neutral1_900),
                    "lightNeutralVariant200" to c(android.R.color.system_neutral2_200),
                    "lightNeutralVariant700" to c(android.R.color.system_neutral2_700),
                    "darkPrimary" to c(android.R.color.system_accent1_200),
                    "darkOnPrimary" to c(android.R.color.system_accent1_800),
                    "darkPrimaryContainer" to c(android.R.color.system_accent1_700),
                    "darkOnPrimaryContainer" to c(android.R.color.system_accent1_100),
                    "darkSecondary" to c(android.R.color.system_accent2_200),
                    "darkOnSecondary" to c(android.R.color.system_accent2_800),
                    "darkSecondaryContainer" to c(android.R.color.system_accent2_700),
                    "darkOnSecondaryContainer" to c(android.R.color.system_accent2_100),
                    "darkTertiary" to c(android.R.color.system_accent3_200),
                    "darkOnTertiary" to c(android.R.color.system_accent3_800),
                    "darkTertiaryContainer" to c(android.R.color.system_accent3_700),
                    "darkOnTertiaryContainer" to c(android.R.color.system_accent3_100),
                    "darkNeutral800" to c(android.R.color.system_neutral1_800),
                    "darkNeutral900" to c(android.R.color.system_neutral1_900),
                    "darkNeutral1000" to c(android.R.color.system_neutral1_1000),
                    "darkNeutralVariant200" to c(android.R.color.system_neutral2_200),
                    "darkNeutralVariant700" to c(android.R.color.system_neutral2_700)
                )
            } catch (_: Throwable) {
                // 部分定制 ROM 可能缺失或禁用系统动态色资源，继续走壁纸取色兜底
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            try {
                val wm = WallpaperManager.getInstance(context)
                val colors = wm?.getWallpaperColors(WallpaperManager.FLAG_SYSTEM)
                if (colors != null) {
                    val result = mutableMapOf<String, Any>(
                        "source" to "wallpaper",
                        "seed" to colors.primaryColor.toArgb()
                    )
                    colors.secondaryColor?.let { result["secondarySeed"] = it.toArgb() }
                    colors.tertiaryColor?.let { result["tertiarySeed"] = it.toArgb() }
                    return result
                }
            } catch (_: Throwable) {
            }
        }

        return null
    }

    private fun tryStartActivity(context: Context, intent: Intent): Boolean {
        return try {
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }
}
