/// Android 应用内校园门户系统 WebView 浏览器页面。
///
/// 安全与生命周期约束：
/// - 仅在用户主动点击某个入口时按需创建，离开页面立即销毁（无后台常驻 WebView）。
/// - 禁用通用 JS-原生桥接与任意本地文件访问。
/// - 导航前强制校验 [PortalUrlPolicy]：可信 `*.ruc.edu.cn` HTTPS 内开，
///   外部/未知站点提示用户后再外开，拒绝不安全协议与证书错误。
/// - 顶部展示真实主机域名、HTTPS 标识、页面标题与加载进度条。
/// - 监听账号退出信号，一旦退出或换号立即阻止导航并关闭页面。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'package:grademonitor/backend/service/portal/portal_download_service.dart';
import 'package:grademonitor/backend/service/portal/portal_models.dart';
import 'package:grademonitor/backend/service/portal/portal_webview_service.dart';
import 'package:grademonitor/core/service/session_service.dart';

class PortalWebViewPage extends StatefulWidget {
  const PortalWebViewPage({
    super.key,
    required this.entry,
    required this.initialUrl,
    required this.account,
    this.isGuide = false,
  });

  final PortalEntry entry;
  final String initialUrl;
  final String account;
  final bool isGuide;

  @override
  State<PortalWebViewPage> createState() => _PortalWebViewPageState();
}

class _PortalWebViewPageState extends State<PortalWebViewPage> {
  WebViewController? _controller;
  late final int _sessionGeneration;
  int _pageNavigationGeneration = 0;
  late String _currentUrl;
  String _pageTitle = '';
  int _progress = 0;
  bool _canGoBack = false;
  bool _initializing = true;
  bool _closingForSessionChange = false;
  String? _rootUrl;
  String? _errorMessage;
  String _bridgeNotice = '';

  final TextEditingController _findController = TextEditingController();
  final FocusNode _findFocusNode = FocusNode();
  bool _findOpen = false;
  int _findMatchCount = 0;
  int _findActiveIndex = 0;
  String _lastFindQuery = '';

  @override
  void initState() {
    super.initState();
    _currentUrl = widget.initialUrl;
    _pageTitle = widget.isGuide ? '${widget.entry.name}（办理指南）' : widget.entry.name;
    _sessionGeneration = PortalWebViewService.instance.generation;
    SessionService.logoutSignal.addListener(_onLogout);
    unawaited(_initWebView());
  }

  @override
  void dispose() {
    _pageNavigationGeneration++;
    SessionService.logoutSignal.removeListener(_onLogout);
    _findController.dispose();
    _findFocusNode.dispose();
    // 离开页面即停止加载并释放控制器引用，禁止后台常驻 WebView。
    _controller?.loadRequest(Uri.parse('about:blank'));
    _controller = null;
    super.dispose();
  }

  Future<List<String>> _handleFileSelector(FileSelectorParams params) async {
    if (!_isGenerationValid()) return const <String>[];
    final navGen = _pageNavigationGeneration;
    final acceptTypes = params.acceptTypes;
    final allowMultiple = params.mode == FileSelectorMode.openMultiple;
    final isCapture = params.isCaptureEnabled;
    final picked = await PortalWebViewService.instance.pickFiles(
      acceptTypes: acceptTypes,
      allowMultiple: allowMultiple,
      isCaptureEnabled: isCapture,
    );
    if (!_isGenerationValid() || navGen != _pageNavigationGeneration) {
      return const <String>[];
    }
    return picked;
  }

  static const Set<String> _downloadExtensions = <String>{
    '.pdf',
    '.doc',
    '.docx',
    '.xls',
    '.xlsx',
    '.ppt',
    '.pptx',
    '.zip',
    '.rar',
    '.7z',
    '.tar',
    '.gz',
    '.csv',
    '.txt',
  };

  bool _isDownloadUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return false;
    final path = uri.path.toLowerCase();
    for (final ext in _downloadExtensions) {
      if (path.endsWith(ext)) return true;
    }
    final query = uri.query.toLowerCase();
    return query.contains('disposition=attachment') ||
        query.contains('response-content-disposition=attachment');
  }

  Future<void> _downloadAuthenticatedFile(String url) async {
    if (!_isGenerationValid()) return;
    final outDir = Directory('${Directory.systemTemp.path}/grademonitor_portal_downloads');
    final res = await PortalDownloadService.download(
      url: url,
      outputDir: outDir,
      isCancelled: () => !_isGenerationValid(),
    );
    if (!mounted || res.cancelled) return;
    if (res.ok && res.file != null) {
      final launched = await launchUrl(
        Uri.file(res.file!.path),
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('文件已下载：${res.file!.path}')),
        );
      }
    } else if (res.message.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.message)),
      );
    }
  }

  void _onLogout() {
    if (!mounted || _closingForSessionChange) return;
    _closingForSessionChange = true;
    _controller?.loadRequest(Uri.parse('about:blank'));
    Navigator.of(context).pop();
  }

  bool _isGenerationValid() =>
      mounted &&
      !_closingForSessionChange &&
      _sessionGeneration == PortalWebViewService.instance.generation;

  Future<void> _initWebView() async {
    final decision = PortalUrlPolicy.evaluate(_currentUrl);
    if (decision == PortalNavigationDecision.blockInsecure) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _errorMessage = '无效链接，无法打开。';
      });
      return;
    }

    if (decision == PortalNavigationDecision.promptExternal) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _errorMessage = '该地址不属于学校主域（${PortalUrlPolicy.displayHost(_currentUrl)}），请在外部浏览器中打开。';
      });
      return;
    }

    if (!PortalWebViewService.instance.isSupported) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _errorMessage = '当前平台不支持应用内门户浏览器，仅 Android 端提供。';
      });
      return;
    }

    // 在导航前等待可信 CAS Cookie 安全桥接结果（属性不全时仅执行一次受控正常重登补采）。
    var syncResult = await PortalWebViewService.instance.syncCasCookiesIfSafe(
      account: widget.account,
      expectedGeneration: _sessionGeneration,
    );
    if (!_isGenerationValid()) return;

    if (!syncResult.ok &&
        (syncResult.reason == 'legacy_incomplete_cookie_attributes' ||
            syncResult.reason == 'legacy_no_structured_cookies')) {
      syncResult = await PortalWebViewService.instance.recoverLegacySessionOnce(
        account: widget.account,
        expectedGeneration: _sessionGeneration,
      );
      if (!_isGenerationValid()) return;
    }

    if (!syncResult.ok &&
        (syncResult.reason == 'legacy_incomplete_cookie_attributes' ||
            syncResult.reason == 'legacy_relogin_failed' ||
            syncResult.reason == 'recovery_already_attempted')) {
      _bridgeNotice = '当前会话缺少完整安全属性且自动补采未完成，请在页内正常完成统一认证登录。';
    } else if (!syncResult.ok && syncResult.reason == 'no_allowed_cas_cookies') {
      _bridgeNotice = '未检测到可复用的 CAS 会话，如需登录请在学校页面自行完成。';
    }

    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.enableZoom(true);

    final platformController = controller.platform;
    if (platformController is AndroidWebViewController) {
      await platformController.setAllowFileAccess(false);
      await platformController.setAllowContentAccess(true);
      await platformController.setMediaPlaybackRequiresUserGesture(true);
      await platformController.setUseWideViewPort(true);
      await platformController.setTextZoom(100);
      await platformController.setOnShowFileSelector(
        (params) => _handleFileSelector(params),
      );
      await platformController.setOnPlatformPermissionRequest((request) {
        // 无法可靠验证子资源/权限请求真实来源，默认拒绝敏感设备权限。
        request.deny();
      });
    }

    await controller.setNavigationDelegate(
      NavigationDelegate(
        onProgress: (p) {
          if (!_isGenerationValid()) return;
          setState(() => _progress = p);
        },
        onPageStarted: (url) {
          if (!_isGenerationValid()) return;
          _pageNavigationGeneration++;
          setState(() {
            _currentUrl = url;
            _errorMessage = null;
            if (_findOpen) {
              _findMatchCount = 0;
              _findActiveIndex = 0;
            }
          });
        },
        onPageFinished: (url) async {
          if (!_isGenerationValid()) return;
          final title = await controller.getTitle();
          final back = await controller.canGoBack();
          if (!_isGenerationValid()) return;
          final host = PortalUrlPolicy.displayHost(url);
          if (_rootUrl == null &&
              url != 'about:blank' &&
              host.isNotEmpty &&
              host != 'cas.ruc.edu.cn') {
            _rootUrl = _normalizeUrlForBack(url);
          }
          setState(() {
            _currentUrl = url;
            _canGoBack = back;
            if (title != null && title.trim().isNotEmpty) {
              _pageTitle = title.trim();
            }
          });
        },
        onUrlChange: (change) async {
          if (!_isGenerationValid()) return;
          final url = change.url;
          if (url == null || url.isEmpty) return;
          final back = await controller.canGoBack();
          if (!_isGenerationValid()) return;
          setState(() {
            _currentUrl = url;
            _canGoBack = back;
          });
        },
        onNavigationRequest: (request) {
          if (!_isGenerationValid()) return NavigationDecision.prevent;
          final url = request.url;
          if (url == 'about:blank') return NavigationDecision.navigate;
          switch (PortalUrlPolicy.evaluate(url)) {
            case PortalNavigationDecision.allowInApp:
              if (request.isMainFrame && _isDownloadUrl(url)) {
                unawaited(_downloadAuthenticatedFile(url));
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            case PortalNavigationDecision.promptExternal:
              if (request.isMainFrame) {
                unawaited(_confirmOpenExternal(url));
              }
              return NavigationDecision.prevent;
            case PortalNavigationDecision.blockInsecure:
              return NavigationDecision.prevent;
          }
        },
        onWebResourceError: (error) {
          if (!_isGenerationValid()) return;
          if (error.isForMainFrame != true) return;
          setState(() {
            if (_webUri(error.url) != null) _currentUrl = error.url!;
            _errorMessage = _formatWebError(error.description, error.errorCode);
          });
        },
        onHttpError: (error) {
          if (!_isGenerationValid()) return;
          final code = error.response?.statusCode ?? 0;
          if (code >= 400 && error.request?.uri.toString() == _currentUrl) {
            setState(() {
              _errorMessage = switch (code) {
                401 => '登录已失效（HTTP 401），请刷新或在学校页面重新登录。',
                403 => '无权限访问该页面（HTTP 403），可能受身份或校园网限制。',
                404 => '学校页面暂不存在或入口已迁移（HTTP 404）。',
                >= 500 => '学校服务暂时不可用或正在维护（HTTP $code）。',
                _ => '页面加载异常（HTTP $code）。',
              };
            });
          }
        },
        onSslAuthError: (error) {
          // 严格拒绝证书错误，绝不绕过 TLS 校验。
          error.cancel();
          if (!_isGenerationValid()) return;
          setState(() {
            _errorMessage = '目标站点证书校验未通过，已停止加载。';
          });
        },
      ),
    );

    if (!_isGenerationValid()) return;
    setState(() {
      _controller = controller;
      _initializing = false;
    });
    await controller.loadRequest(Uri.parse(_currentUrl));
  }

  String _formatWebError(String description, int code) {
    final lower = description.toLowerCase();
    if (lower.contains('err_name_not_resolved') ||
        lower.contains('err_internet_disconnected') ||
        lower.contains('err_network')) {
      return '无法连接学校服务，请检查网络或确认是否需要连接校园网 / VPN。';
    }
    if (lower.contains('timed_out') || lower.contains('timeout')) {
      return '连接学校服务超时，请稍后重试。';
    }
    if (lower.contains('ssl') || lower.contains('cert')) {
      return '目标站点安全证书异常，已阻止访问。';
    }
    return '页面加载失败（$code）：$description';
  }

  Future<void> _confirmOpenExternal(String url) async {
    if (!mounted) return;
    final host = PortalUrlPolicy.displayHost(url);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('打开外部网站'),
        content: Text('即将离开学校域名并前往外部站点：\n$host\n\n是否使用系统浏览器打开？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('外部打开'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _openInBrowser(url);
  }

  Uri? _webUri(String? url) {
    final uri = Uri.tryParse(url ?? '');
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri;
  }

  Future<void> _openInBrowser([String? target]) async {
    var uri = _webUri(target ?? _currentUrl);
    if (target == null && _errorMessage == null) {
      try {
        uri = _webUri(await _controller?.currentUrl()) ?? uri;
      } catch (_) {
        // WebView 读取失败时沿用最近一次导航地址。
      }
    }
    if (!_isGenerationValid()) return;
    try {
      if (uri != null &&
          await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // 系统未提供可用的浏览器。
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法在浏览器中打开此网页')),
    );
  }

  Future<void> _clearPageFind() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.runJavaScript('''
(function() {
  function clearDoc(doc) {
    if (!doc) return;
    var marks = doc.querySelectorAll('mark[data-gm-find="1"]');
    for (var i = 0; i < marks.length; i++) {
      var m = marks[i];
      var p = m.parentNode;
      if (p) {
        p.replaceChild(doc.createTextNode(m.textContent || ''), m);
        p.normalize();
      }
    }
  }
  clearDoc(document);
  var frames = document.querySelectorAll('iframe');
  for (var i = 0; i < frames.length; i++) {
    try { clearDoc(frames[i].contentDocument); } catch (_) {}
  }
  window.__gmFindMatches = [];
  window.__gmFindIndex = 0;
})();
''');
    } catch (_) {}
  }

  Future<void> _runPageFind(String query, {int? jumpTo}) async {
    final controller = _controller;
    if (controller == null) return;
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      await _clearPageFind();
      if (mounted) {
        setState(() {
          _lastFindQuery = '';
          _findMatchCount = 0;
          _findActiveIndex = 0;
        });
      }
      return;
    }

    final encodedQuery = jsonEncode(trimmed);
    final wantJump = jumpTo ?? (trimmed == _lastFindQuery ? _findActiveIndex : 0);
    final script = '''
(function() {
  var q = $encodedQuery.toLowerCase();
  function clearDoc(doc) {
    if (!doc) return;
    var marks = doc.querySelectorAll('mark[data-gm-find="1"]');
    for (var i = 0; i < marks.length; i++) {
      var m = marks[i];
      var p = m.parentNode;
      if (p) {
        p.replaceChild(doc.createTextNode(m.textContent || ''), m);
        p.normalize();
      }
    }
  }
  function collectMatches(doc, out) {
    if (!doc || !doc.body) return;
    var walker = doc.createTreeWalker(
      doc.body,
      NodeFilter.SHOW_TEXT,
      {
        acceptNode: function(node) {
          if (!node.nodeValue || node.nodeValue.toLowerCase().indexOf(q) === -1) {
            return NodeFilter.FILTER_REJECT;
          }
          var el = node.parentElement;
          if (!el) return NodeFilter.FILTER_REJECT;
          var tag = el.tagName;
          if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT' || tag === 'TEXTAREA' || tag === 'INPUT') {
            return NodeFilter.FILTER_REJECT;
          }
          var style = doc.defaultView ? doc.defaultView.getComputedStyle(el) : null;
          if (style && (style.display === 'none' || style.visibility === 'hidden')) {
            return NodeFilter.FILTER_REJECT;
          }
          return NodeFilter.FILTER_ACCEPT;
        }
      }
    );
    var nodes = [];
    var n;
    while ((n = walker.nextNode())) nodes.push(n);
    for (var i = 0; i < nodes.length; i++) {
      var textNode = nodes[i];
      var text = textNode.nodeValue || '';
      var lower = text.toLowerCase();
      var idx = lower.indexOf(q);
      if (idx === -1) continue;
      var frag = doc.createDocumentFragment();
      var last = 0;
      while (idx !== -1 && out.length < 300) {
        if (idx > last) {
          frag.appendChild(doc.createTextNode(text.slice(last, idx)));
        }
        var mark = doc.createElement('mark');
        mark.setAttribute('data-gm-find', '1');
        mark.style.backgroundColor = '#FEF08A';
        mark.style.color = '#111827';
        mark.style.borderRadius = '3px';
        mark.style.padding = '0 1px';
        mark.textContent = text.slice(idx, idx + q.length);
        frag.appendChild(mark);
        out.push(mark);
        last = idx + q.length;
        idx = lower.indexOf(q, last);
      }
      if (last < text.length) {
        frag.appendChild(doc.createTextNode(text.slice(last)));
      }
      if (textNode.parentNode) {
        textNode.parentNode.replaceChild(frag, textNode);
      }
    }
  }
  clearDoc(document);
  var matches = [];
  collectMatches(document, matches);
  var frames = document.querySelectorAll('iframe');
  for (var f = 0; f < frames.length; f++) {
    try {
      clearDoc(frames[f].contentDocument);
      collectMatches(frames[f].contentDocument, matches);
    } catch (_) {}
  }
  window.__gmFindMatches = matches;
  if (matches.length === 0) {
    window.__gmFindIndex = 0;
    return JSON.stringify({ total: 0, index: 0 });
  }
  var target = (($wantJump % matches.length) + matches.length) % matches.length;
  window.__gmFindIndex = target;
  for (var k = 0; k < matches.length; k++) {
    var mk = matches[k];
    if (k === target) {
      mk.style.backgroundColor = '#FB923C';
      mk.style.boxShadow = '0 0 0 2px #EA580C';
      try { mk.scrollIntoView({ behavior: 'smooth', block: 'center', inline: 'center' }); } catch (_) { mk.scrollIntoView(); }
    } else {
      mk.style.backgroundColor = '#FEF08A';
      mk.style.boxShadow = 'none';
    }
  }
  return JSON.stringify({ total: matches.length, index: target + 1 });
})();
''';
    try {
      final raw = await controller.runJavaScriptReturningResult(script);
      var text = raw.toString();
      if (text.startsWith('"') && text.endsWith('"')) {
        text = jsonDecode(text).toString();
      }
      final decoded = jsonDecode(text);
      if (decoded is Map && mounted) {
        final total = (decoded['total'] as num?)?.toInt() ?? 0;
        final index = (decoded['index'] as num?)?.toInt() ?? 0;
        setState(() {
          _lastFindQuery = trimmed;
          _findMatchCount = total;
          _findActiveIndex = total > 0 ? (index - 1).clamp(0, total - 1) : 0;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _findMatchCount = 0;
          _findActiveIndex = 0;
        });
      }
    }
  }

  Future<void> _stepPageFind(int delta) async {
    final controller = _controller;
    if (controller == null || _findMatchCount <= 0) return;
    final nextIdx = (_findActiveIndex + delta + _findMatchCount) % _findMatchCount;
    try {
      await controller.runJavaScript('''
(function() {
  var matches = window.__gmFindMatches || [];
  if (!matches.length) return;
  var target = $nextIdx;
  if (target < 0 || target >= matches.length) target = 0;
  window.__gmFindIndex = target;
  for (var k = 0; k < matches.length; k++) {
    var mk = matches[k];
    if (k === target) {
      mk.style.backgroundColor = '#FB923C';
      mk.style.boxShadow = '0 0 0 2px #EA580C';
      try { mk.scrollIntoView({ behavior: 'smooth', block: 'center', inline: 'center' }); } catch (_) { mk.scrollIntoView(); }
    } else {
      mk.style.backgroundColor = '#FEF08A';
      mk.style.boxShadow = 'none';
    }
  }
})();
''');
      if (mounted) setState(() => _findActiveIndex = nextIdx);
    } catch (_) {}
  }

  void _toggleFindBar() {
    if (_findOpen) {
      unawaited(_clearPageFind());
      setState(() {
        _findOpen = false;
        _findMatchCount = 0;
        _findActiveIndex = 0;
        _lastFindQuery = '';
      });
      _findController.clear();
      return;
    }
    setState(() => _findOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocusNode.requestFocus();
    });
  }

  String _normalizeUrlForBack(String url) {
    final trimmed = url.trim();
    if (trimmed.endsWith('/') && trimmed.length > 1) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  Future<void> _handleBack() async {
    final controller = _controller;
    if (controller == null) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    final before = _normalizeUrlForBack(_currentUrl);
    if (_rootUrl != null && before == _rootUrl) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    if (await controller.canGoBack()) {
      await controller.goBack();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (!mounted) return;
      final afterRaw = await controller.currentUrl() ?? '';
      final afterHost = PortalUrlPolicy.displayHost(afterRaw);
      final after = _normalizeUrlForBack(afterRaw);
      final back = await controller.canGoBack();
      if (!mounted) return;
      setState(() {
        if (afterRaw.isNotEmpty) _currentUrl = afterRaw;
        _canGoBack = back;
      });
      if (afterRaw == 'about:blank' ||
          afterHost == 'cas.ruc.edu.cn' ||
          after == before) {
        Navigator.of(context).pop();
      }
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final host = PortalUrlPolicy.displayHost(_currentUrl);
    final isHttps = _currentUrl.toLowerCase().startsWith('https://');

    return PopScope(
      canPop: !_canGoBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_handleBack());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close_rounded),
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
          ),
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _pageTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isHttps ? Icons.lock_outline_rounded : Icons.warning_amber_rounded,
                    size: 12,
                    color: isHttps ? colorScheme.primary : colorScheme.error,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      host.isEmpty ? '未知站点' : host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: '后退',
              onPressed: _canGoBack ? () => unawaited(_handleBack()) : null,
            ),
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: '刷新',
              onPressed: _controller == null
                  ? null
                  : () {
                      setState(() => _errorMessage = null);
                      unawaited(_controller!.reload());
                    },
            ),
            IconButton(
              icon: Icon(
                _findOpen ? Icons.search_off_rounded : Icons.search_rounded,
              ),
              color: _findOpen ? colorScheme.primary : null,
              tooltip: '查找页面内容',
              onPressed: _controller == null ? null : _toggleFindBar,
            ),
            IconButton(
              icon: const Icon(Icons.open_in_browser_rounded),
              tooltip: '在浏览器中打开',
              onPressed: () => unawaited(_openInBrowser()),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(2),
            child: _progress > 0 && _progress < 100
                ? LinearProgressIndicator(value: _progress / 100, minHeight: 2)
                : const SizedBox(height: 2),
          ),
        ),
        body: Column(
          children: [
            if (_findOpen)
              Material(
                color: colorScheme.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _findController,
                          focusNode: _findFocusNode,
                          textInputAction: TextInputAction.search,
                          onChanged: (v) => unawaited(_runPageFind(v, jumpTo: 0)),
                          onSubmitted: (v) {
                            if (v.trim() == _lastFindQuery &&
                                _findMatchCount > 0) {
                              unawaited(_stepPageFind(1));
                            } else {
                              unawaited(_runPageFind(v, jumpTo: 0));
                            }
                          },
                          style: const TextStyle(fontSize: 14),
                          decoration: InputDecoration(
                            hintText: '在页面中查找（如 1001）',
                            hintStyle: TextStyle(
                              fontSize: 13,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            isDense: true,
                            filled: true,
                            fillColor: colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.7),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(999),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(999),
                              borderSide: BorderSide.none,
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(999),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (_lastFindQuery.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            _findMatchCount == 0
                                ? '0/0'
                                : '${_findActiveIndex + 1}/$_findMatchCount',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: _findMatchCount == 0
                                  ? colorScheme.error
                                  : colorScheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      IconButton(
                        icon: const Icon(Icons.keyboard_arrow_up_rounded),
                        tooltip: '上一个',
                        visualDensity: VisualDensity.compact,
                        onPressed: _findMatchCount > 0
                            ? () => unawaited(_stepPageFind(-1))
                            : null,
                      ),
                      IconButton(
                        icon: const Icon(Icons.keyboard_arrow_down_rounded),
                        tooltip: '下一个',
                        visualDensity: VisualDensity.compact,
                        onPressed: _findMatchCount > 0
                            ? () => unawaited(_stepPageFind(1))
                            : null,
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 20),
                        tooltip: '关闭查找',
                        visualDensity: VisualDensity.compact,
                        onPressed: _toggleFindBar,
                      ),
                    ],
                  ),
                ),
              ),
            if (_bridgeNotice.isNotEmpty)
              Material(
                color: colorScheme.secondaryContainer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: colorScheme.onSecondaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _bridgeNotice,
                          style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 16),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _bridgeNotice = ''),
                      ),
                    ],
                  ),
                ),
              ),
            if (widget.entry.requiresInSiteSelect &&
                widget.entry.inSitePathHint.isNotEmpty &&
                !widget.isGuide)
              Material(
                color: colorScheme.surfaceContainerHighest,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        Icons.route_rounded,
                        size: 16,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '需站内选择：${widget.entry.inSitePathHint}',
                          style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: _initializing
                  ? const Center(child: CircularProgressIndicator())
                  : _errorMessage != null
                  ? _buildErrorView(colorScheme)
                  : (_controller != null
                      ? WebViewWidget(controller: _controller!)
                      : _buildErrorView(colorScheme)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorView(ColorScheme colorScheme) {
    final host = PortalUrlPolicy.displayHost(_currentUrl);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 48,
              color: colorScheme.error.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 12),
            Text(
              _errorMessage ?? '页面暂不可用',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: colorScheme.onSurface),
            ),
            if (host.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '目标主机：$host',
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (_controller != null)
                  FilledButton.icon(
                    onPressed: () {
                      setState(() => _errorMessage = null);
                      unawaited(_controller!.reload());
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('重试'),
                  ),
                if (PortalUrlPolicy.evaluate(_currentUrl) ==
                    PortalNavigationDecision.promptExternal)
                  OutlinedButton.icon(
                    onPressed: () => unawaited(_confirmOpenExternal(_currentUrl)),
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: const Text('系统浏览器打开'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
