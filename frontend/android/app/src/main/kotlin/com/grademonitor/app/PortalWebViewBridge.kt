package com.grademonitor.app

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebStorage
import android.webkit.WebView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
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
    private val mainHandler = Handler(Looper.getMainLooper())

    fun attach(context: Context, engine: FlutterEngine) {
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

                else -> result.notImplemented()
            }
        }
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
