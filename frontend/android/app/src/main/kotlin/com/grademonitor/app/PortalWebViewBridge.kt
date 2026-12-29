package com.grademonitor.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebStorage
import android.webkit.WebView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicInteger

/**
 * Android 校园门户 WebView 原生桥接（`com.grademonitor.app/portal_webview`）。
 *
 * 职责：
 * - 仅在校验来源（HTTPS + 可信主机）且 Cookie 属性完整时，按 RFC 6265 语义
 *   将必要的 CAS 会话 Cookie 写入系统 [CookieManager]，并等待全部回调完成后再 flush。
 * - 提供统一的退出/换号清理能力：清理 Cookie、WebStorage、缓存与历史，并等待回调完成。
 * - 查询当前系统 WebView 包名与版本，供验收记录使用。
 * - 严禁日志输出任何 Cookie 值、账号或票据。
 */
object PortalWebViewBridge {
    const val CHANNEL_NAME = "com.grademonitor.app/portal_webview"
    private const val REQ_PICK_FILES_BASE = 9411
    private const val REQ_PICK_FILES_SPAN = 500
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activityRef: WeakReference<Activity>? = null
    private var pendingFileResult: MethodChannel.Result? = null
    private var pendingFileActivityRef: WeakReference<Activity>? = null
    private var pendingFileAllowMultiple: Boolean = false
    private val fileRequestSeq = AtomicInteger(0)
    private var pendingFileRequestCode: Int = -1

    fun attach(context: Context, engine: FlutterEngine) {
        if (context is Activity) {
            activityRef = WeakReference(context)
        }
        val appContext = context.applicationContext
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getWebViewVersion" -> {
                    result.success(readWebViewVersion())
                }

                "setScopedCookies" -> {
                    val rawCookies = call.argument<List<Map<String, Any?>>>("cookies")
                    if (rawCookies == null) {
                        result.success(mapOf("ok" to false, "applied" to 0, "reason" to "missing_cookies"))
                        return@setMethodCallHandler
                    }
                    setScopedCookies(rawCookies) { payload ->
                        result.success(payload)
                    }
                }

                "clearAll" -> {
                    clearAll(appContext) { ok ->
                        result.success(ok)
                    }
                }

                "pickFiles" -> {
                    val acceptTypes = call.argument<List<String>>("acceptTypes").orEmpty()
                    val allowMultiple = call.argument<Boolean>("allowMultiple") == true
                    pickFiles(acceptTypes, allowMultiple, result)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun pickFiles(
        acceptTypes: List<String>,
        allowMultiple: Boolean,
        result: MethodChannel.Result
    ) {
        val activity = activityRef?.get()
        if (activity == null || activity.isFinishing) {
            result.success(emptyList<String>())
            return
        }
        if (pendingFileResult != null) {
            result.success(emptyList<String>())
            return
        }
        val reqCode = REQ_PICK_FILES_BASE + (fileRequestSeq.incrementAndGet() % REQ_PICK_FILES_SPAN)
        pendingFileRequestCode = reqCode
        pendingFileResult = result
        pendingFileActivityRef = WeakReference(activity)
        pendingFileAllowMultiple = allowMultiple

        val normalizedTypes = acceptTypes
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
        pendingFileAcceptTypes = normalizedTypes
        val mimeType = when {
            normalizedTypes.size == 1 && normalizedTypes[0].contains('/') -> normalizedTypes[0]
            else -> "*/*"
        }

        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            if (normalizedTypes.size > 1) {
                putExtra(Intent.EXTRA_MIME_TYPES, normalizedTypes.toTypedArray())
            }
            if (allowMultiple) {
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
        }
        try {
            activity.startActivityForResult(Intent.createChooser(intent, "选择文件"), reqCode)
        } catch (_: Throwable) {
            if (pendingFileRequestCode == reqCode) {
                pendingFileResult = null
                pendingFileActivityRef = null
                pendingFileAllowMultiple = false
                pendingFileRequestCode = -1
            }
            result.success(emptyList<String>())
        }
    }

    private const val MAX_MULTI_SELECT_FILES = 20
    private var pendingFileAcceptTypes: List<String> = emptyList()

    fun onActivityResult(activity: Activity, requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode < REQ_PICK_FILES_BASE ||
            requestCode >= REQ_PICK_FILES_BASE + REQ_PICK_FILES_SPAN
        ) {
            return false
        }
        if (requestCode != pendingFileRequestCode) {
            return true
        }
        if (pendingFileActivityRef?.get() !== activity) {
            return true
        }
        val callback = pendingFileResult
        val allowMultiple = pendingFileAllowMultiple
        val acceptTypes = pendingFileAcceptTypes
        pendingFileResult = null
        pendingFileActivityRef = null
        pendingFileAllowMultiple = false
        pendingFileAcceptTypes = emptyList()
        pendingFileRequestCode = -1
        if (callback == null) return true
        if (resultCode != Activity.RESULT_OK || data == null) {
            callback.success(emptyList<String>())
            return true
        }
        val uris = mutableListOf<String>()
        val clip = data.clipData
        val rawUris = mutableListOf<android.net.Uri>()
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { rawUris.add(it) }
                if (!allowMultiple && rawUris.isNotEmpty()) break
                if (rawUris.size >= MAX_MULTI_SELECT_FILES) break
            }
        } else {
            data.data?.let { rawUris.add(it) }
        }
        for (uri in rawUris) {
            if (!isReadableAndAllowed(activity, uri, acceptTypes)) continue
            val s = uri.toString().trim()
            if (s.isNotEmpty()) {
                uris.add(s)
                if (!allowMultiple) break
            }
        }
        callback.success(uris)
        return true
    }

    private fun isReadableAndAllowed(
        activity: Activity,
        uri: android.net.Uri,
        acceptTypes: List<String>,
    ): Boolean {
        val readable = try {
            activity.contentResolver.openAssetFileDescriptor(uri, "r")?.use { true } ?: false
        } catch (_: Throwable) {
            false
        }
        if (!readable) return false
        val mimeFilters = acceptTypes.filter { it.contains('/') && it != "*/*" }
        if (mimeFilters.isEmpty()) return true
        val actualMime = activity.contentResolver.getType(uri)?.lowercase() ?: return true
        return mimeFilters.any { filter ->
            val f = filter.lowercase()
            if (f.endsWith("/*")) {
                actualMime.startsWith(f.removeSuffix("*"))
            } else {
                actualMime == f
            }
        }
    }

    fun dispose(activity: Activity? = null) {
        if (activity != null) {
            val currentOwner = pendingFileActivityRef?.get()
            if (currentOwner != null && currentOwner !== activity) {
                return
            }
            val currentActivity = activityRef?.get()
            if (currentActivity === activity) {
                activityRef = null
            }
        } else {
            activityRef = null
        }
        pendingFileResult?.success(emptyList<String>())
        pendingFileResult = null
        pendingFileActivityRef = null
        pendingFileAllowMultiple = false
        pendingFileRequestCode = -1
    }

    private fun readWebViewVersion(): Map<String, Any> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val pkg = WebView.getCurrentWebViewPackage()
                mapOf(
                    "packageName" to (pkg?.packageName ?: "unknown"),
                    "versionName" to (pkg?.versionName ?: "unknown"),
                    "androidSdk" to Build.VERSION.SDK_INT,
                    "androidRelease" to (Build.VERSION.RELEASE ?: "")
                )
            } else {
                mapOf(
                    "packageName" to "legacy",
                    "versionName" to "unknown",
                    "androidSdk" to Build.VERSION.SDK_INT,
                    "androidRelease" to (Build.VERSION.RELEASE ?: "")
                )
            }
        } catch (_: Throwable) {
            mapOf(
                "packageName" to "unavailable",
                "versionName" to "unknown",
                "androidSdk" to Build.VERSION.SDK_INT,
                "androidRelease" to (Build.VERSION.RELEASE ?: "")
            )
        }
    }

    private fun setScopedCookies(
        cookies: List<Map<String, Any?>>,
        callback: (Map<String, Any>) -> Unit
    ) {
        mainHandler.post {
            val cm = try {
                CookieManager.getInstance()
            } catch (_: Throwable) {
                callback(mapOf("ok" to false, "applied" to 0, "reason" to "cookie_manager_unavailable"))
                return@post
            }

            cm.setAcceptCookie(true)
            val validEntries = mutableListOf<Pair<String, String>>()
            var skipped = 0

            for (c in cookies) {
                val originUrl = (c["originUrl"] as? String)?.trim().orEmpty()
                val name = (c["name"] as? String)?.trim().orEmpty()
                val value = (c["value"] as? String).orEmpty()
                val domain = (c["domain"] as? String)?.trim()?.lowercase(Locale.ROOT).orEmpty()
                val path = (c["path"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "/"
                val secure = c["secure"] == true
                val httpOnly = c["httpOnly"] == true
                val hostOnly = c["hostOnly"] == true
                val sameSite = (c["sameSite"] as? String)?.trim()
                val expires = (c["expires"] as? Number)?.toLong()
                val attrComplete = c["attrComplete"] == true

                if (!originUrl.startsWith("https://") ||
                    name.isEmpty() ||
                    value.isEmpty() ||
                    domain.isEmpty() ||
                    !attrComplete
                ) {
                    skipped++
                    continue
                }

                // 仅允许 ruc.edu.cn 及其子域且必须为 HTTPS 原始来源
                val host = try {
                    android.net.Uri.parse(originUrl).host?.lowercase(Locale.ROOT).orEmpty()
                } catch (_: Throwable) {
                    ""
                }
                if (host.isEmpty() || !(host == "ruc.edu.cn" || host.endsWith(".ruc.edu.cn"))) {
                    skipped++
                    continue
                }

                val bareDomain = domain.removePrefix(".")
                val domainMatches = host == bareDomain || (!hostOnly && host.endsWith(".$bareDomain"))
                if (!domainMatches) {
                    skipped++
                    continue
                }

                val header = buildString {
                    append(name).append('=').append(value)
                    if (!hostOnly) {
                        append("; Domain=").append(if (domain.startsWith(".")) domain else ".$domain")
                    }
                    append("; Path=").append(path)
                    if (secure) append("; Secure")
                    if (httpOnly) append("; HttpOnly")
                    if (!sameSite.isNullOrEmpty() && sameSite in listOf("Lax", "Strict", "None")) {
                        append("; SameSite=").append(sameSite)
                    }
                    if (expires != null && expires > 0L) {
                        append("; Expires=").append(formatHttpDate(expires * 1000L))
                    }
                }
                validEntries.add(originUrl to header)
            }

            if (validEntries.isEmpty()) {
                callback(
                    mapOf(
                        "ok" to false,
                        "applied" to 0,
                        "skipped" to skipped,
                        "reason" to "no_bridge_safe_cookies"
                    )
                )
                return@post
            }

            val remaining = AtomicInteger(validEntries.size)
            val applied = AtomicInteger(0)
            for ((url, header) in validEntries) {
                cm.setCookie(url, header) { ok ->
                    if (ok) applied.incrementAndGet()
                    if (remaining.decrementAndGet() == 0) {
                        cm.flush()
                        val count = applied.get()
                        callback(
                            mapOf(
                                "ok" to (count == validEntries.size),
                                "applied" to count,
                                "skipped" to skipped,
                                "reason" to if (count == validEntries.size) "" else "partial_cookie_reject"
                            )
                        )
                    }
                }
            }
        }
    }

    private fun clearAll(appContext: Context, callback: (Boolean) -> Unit) {
        mainHandler.post {
            try {
                val cm = CookieManager.getInstance()
                cm.removeAllCookies { _ ->
                    cm.removeSessionCookies { _ ->
                        cm.flush()
                        try {
                            WebStorage.getInstance().deleteAllData()
                        } catch (_: Throwable) {
                        }
                        try {
                            val tempWebView = WebView(appContext)
                            tempWebView.clearCache(true)
                            tempWebView.clearHistory()
                            tempWebView.clearFormData()
                            tempWebView.destroy()
                        } catch (_: Throwable) {
                        }
                        callback(true)
                    }
                }
            } catch (_: Throwable) {
                callback(false)
            }
        }
    }

    private fun formatHttpDate(epochMillis: Long): String {
        val sdf = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US)
        sdf.timeZone = TimeZone.getTimeZone("GMT")
        return sdf.format(Date(epochMillis))
    }
}
