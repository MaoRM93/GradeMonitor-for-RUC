import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, HttpClient, FileMode, Platform, Process;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../backend/storage/app_prefs_storage.dart';
import '../../backend/storage/feature_gates_storage.dart';
import '../../backend/storage/telemetry_channel.dart';
import '../../core/constants/api_path.dart';
import '../../core/constants/api_token.dart';
import '../logger/app_logger.dart';
import 'android_platform_service.dart';
import 'feature_gate_service.dart';
import 'ios_platform_service.dart';
import 'notification_service.dart';
import 'platform_info.dart';
import 'ui_prefs_service.dart';
import 'update_verifier.dart';

/// 一个弹窗持有一个下载任务。暂停保留断点，取消只清理该任务的临时文件。
class UpdateDownload {
  final _requests = <CancelToken>{};
  File? _part;
  bool _active = false;
  bool paused = false;
  bool cancelled = false;

  void pause() {
    paused = true;
    for (final request in _requests) {
      request.cancel();
    }
  }

  void cancel() {
    cancelled = true;
    pause();
    if (!_active) _discard();
  }

  void _discard() {
    final file = _part;
    if (file != null && file.existsSync()) file.deleteSync();
    _part = null;
  }

  void _check() {
    if (paused || cancelled) throw StateError('下载已停止');
  }
}

/// GitHub Release 的安装包资源
class ReleaseAsset {
  /// 资源文件名（如 GradeMonitor-108.1.0.100-macOS.zip）
  final String name;

  /// 浏览器下载地址（browser_download_url）
  final String url;

  /// 文件大小（字节）
  final int size;

  /// GitHub 服务端计算的摘要（形如 `sha256:abc…`）；旧 Release 可能为空。
  ///
  /// 来自 Releases API 的 `digest` 字段，仅作辅助提示——真正的信任锚是
  /// 发布包签名清单（见 [UpdateVerifier]），因为 digest 与资产同源，
  /// 资产被替换时 digest 也会跟着被替换。
  final String digest;

  /// 备用下载地址（国内源失败时自动回退至国际源，按顺序尝试）
  final List<String> fallbackUrls;

  const ReleaseAsset({
    required this.name,
    required this.url,
    required this.size,
    this.digest = '',
    this.fallbackUrls = const [],
  });

  /// 摘要的裸 hex 部分（无 `sha256:` 前缀），无法解析时为空
  String get digestHex {
    final d = digest.trim().toLowerCase();
    if (d.isEmpty) return '';
    final idx = d.indexOf(':');
    return idx >= 0 ? d.substring(idx + 1) : d;
  }
}

/// 检查更新结果
class UpdateCheckResult {
  /// 请求与解析是否成功（失败时 [error] 说明原因）
  final bool ok;

  /// 是否存在新版本
  final bool hasUpdate;

  /// 最新版本号（去除 tag 前缀 v 及后缀）
  final String latestVersion;

  /// 更新说明（release body）
  final String releaseNotes;

  /// 该 Release 附带的安装包资源列表
  final List<ReleaseAsset> assets;

  /// 失败原因（手动检查时提示用户）
  final String? error;

  /// 从 Release 正文解析出的本平台签名清单（可能多份）。
  ///
  /// 同一平台可能同时发布 `.zip`（应用内自动更新）与 `.dmg`（手动下载安装），
  /// 两者 sha256 不同，必须各持一块清单，由 [manifestFor] 按实际资产名挑。
  final List<SignedManifest> manifests;

  /// 本次检查命中的更新源标识（如“国内源”或“国际源（GitHub）”）
  final String source;

  /// 是否为预发行版本（prerelease）
  final bool isPrerelease;

  /// 当前已安装版本对应的更新日志（若匹配到当前版本则优先展示，否则在最新版场景下回退至 [releaseNotes]）
  final String currentReleaseNotes;

  /// [currentReleaseNotes] 对应的版本号（用于弹窗标题标注）
  final String currentNotesVersion;

  const UpdateCheckResult({
    required this.ok,
    this.hasUpdate = false,
    this.latestVersion = '',
    this.releaseNotes = '',
    this.assets = const [],
    this.error,
    this.manifests = const [],
    this.source = '',
    this.isPrerelease = false,
    this.currentReleaseNotes = '',
    this.currentNotesVersion = '',
  });

  /// 挑出与 [asset] 同名的那一份清单；没有则返回 null。
  ///
  /// 返回 null 意味着**无法校验**，安装时必须拒绝自动安装并降级为手动。
  SignedManifest? manifestFor(ReleaseAsset? asset) {
    if (asset == null) return null;
    return UpdateVerifier.selectForAsset(manifests, asset.name);
  }

  /// 本平台的第一份清单（仅用于“是否发布了清单”这类粗略判断）
  SignedManifest? get manifest => manifests.isEmpty ? null : manifests.first;
}

/// 提示的类别
enum NoticeKind {
  /// 停用页（红色）：正式远程控制 Release 存在时触发，确认后退出程序
  killSwitch,

  /// 开发者重要提醒页（蓝色）：正式远程控制 Release 存在时触发，确认后仅关闭页面
  developerNotice,

  /// 通知广播：114 号段里 513/514/515 之外的 tag（如 114.100），
  /// 只在程序右上角弹一张提示卡，正文纯文本展示，点“好”关闭。
  broadcast,
}

/// 一次被命中的 Release 提示记录（原文 body 交给 Markdown 渲染）
class ReleaseNotice {
  final NoticeKind kind;

  /// '114.514' / '114.513' / '114.515'
  final String tag;

  /// 预留标题（release name，可为空）
  final String title;

  /// release body，Markdown 原文
  final String body;

  const ReleaseNotice({
    required this.kind,
    required this.tag,
    this.title = '',
    required this.body,
  });
}

/// GitHub Release 更新与全局禁用服务
///
/// - 检查更新：GitHub Releases API（收纯文本后手动 jsonDecode），
///   超时 20 秒，失败后最多重试 3 次
/// - 远程停用开关：按 tag 精确请求 114.514 / 114.513，存在即全屏禁用应用
/// - 开发者提醒：按 tag 精确请求 114.515，存在即弹蓝色提醒页（不禁用）
/// - 防滥用检测（双通道）：
///   · 客户端滑动窗口：60 秒内查询超过阈值主动禁用
///   · 后端标记轮询：读取后端监控状态中的滥用标记
class UpdateService {
  static final UpdateService _instance = UpdateService._();
  factory UpdateService() => _instance;

  UpdateService._() {
    _dio = Dio(
      BaseOptions(
        connectTimeout: _timeout,
        receiveTimeout: _timeout,
        sendTimeout: _timeout,
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'GradeMonitor-UpdateCheck',
        },
        validateStatus: (status) => status != null && status < 500,
      ),
    );
  }

  // ---- 常量 ----

  static const String repoOwner = 'MaoRM93';
  static const String repoName = 'GradeMonitor-for-RUC';
  static const String repoUrl = 'https://github.com/$repoOwner/$repoName';
  static const String cnbMirrorOrigin = 'https://cnb.cool';
  static const String cnbMirrorDownloadPrefix =
      '/Roaming593/GradeMonitor/-/releases/download/';
  static const String cnbMirrorReleasesUrl =
      '$cnbMirrorOrigin/Roaming593/GradeMonitor/-/releases';

  /// 停用开关（主）：GitHub Release 存在该 tag 时全屏禁用应用
  static const String killSwitchVersion = 'service-suspension';

  /// 停用开关（备）：514 不存在时的次级停用 tag
  static const String killSwitchVersionFallback = 'service-suspension-fallback';

  /// 开发者重要提醒页对应的 Release tag
  static const String developerNoticeVersion = 'developer-alert';

  /// 通知广播号段：tag 的**首段**是 114（如 `114.100`）。
  ///
  /// 只认首段，末位是 114 的版本号（如 `108.1.0.114`）不属于号段，
  /// 仍按正常“检查更新”处理。
  static const String noticeSeriesPrefix = '114';

  /// 仅控制旧 114 普通广播；蓝屏/红屏保留独立探测与显示能力。
  static const bool enableLegacy114BroadcastNotices = true;
  static const String legacyBroadcastDisableVersion = '114.512';

  /// 远程功能开关（Flag-1xxx）指令频道：`control-v<rev>`。
  ///
  /// 这类 tag 的正文里是 Ed25519 签名的开关块，由后端 `remote_gates.py` 拉取
  /// 并验签应用，前端完全不参与解析。这里只需要把它**排除出版本比较**——
  /// 否则控制配置可能被误当成新版本，给所有用户弹
  /// 一个装不上的"发现新版本"。
  static const String gateConfigPrefix = 'control-v';

  /// 静态培养方案加密附件专用 Release tag 前缀（如 `curricula-v1`）。
  ///
  /// 仅供移动端按需下载 `.pdf.enc`，绝不参与应用版本比较。
  static const String curriculaAssetPrefix = 'curricula-';

  /// 号段内已被专用页面占用的 tag，其余同类 tag 走右上角提示
  static const List<String> reservedNoticeTags = [
    killSwitchVersion,
    killSwitchVersionFallback,
    developerNoticeVersion,
    legacyBroadcastDisableVersion,
  ];

  /// 全部远程能力共享同一份 Release 列表缓存：更新、红/蓝屏、广播都不能各自
  /// 再发请求，否则反复启动很容易耗尽 GitHub 匿名 API 限额。
  static const String _releasesListApi =
      'https://api.github.com/repos/$repoOwner/$repoName/releases?per_page=100';

  /// 最近一次成功检查的结果，手动与后台检查共用。
  static final updateAvailable = ValueNotifier<bool>(false);

  /// 仅在成功取得正式版后更新，网络失败时沿用上次判断。
  static final isBetaBuild = ValueNotifier<bool>(false);

  static const Duration _timeout = Duration(seconds: 20);
  static const int _maxRetries = 3;
  static const Duration _retryDelay = Duration(seconds: 2);
  static const Duration _releaseCacheTtl = Duration(minutes: 5);

  List<Map<String, dynamic>>? _releaseCache;
  DateTime? _releaseCacheAt;
  Future<List<Map<String, dynamic>>?>? _releaseListInFlight;
  List<Map<String, dynamic>>? _cnbReleaseCache;
  DateTime? _cnbReleaseCacheAt;
  Future<List<Map<String, dynamic>>?>? _cnbReleaseListInFlight;
  String? _androidMirrorUrlCache;
  DateTime? _androidMirrorUrlCacheAt;

  /// 是否在检查更新时纳入 GitHub 与 CNB 的 prerelease 版本。
  static bool get checkBetaUpdatesEnabled => AppPrefsStorage.readBool(
    AppPrefsStorage.updateCheckBetaUpdates,
    fallback: false,
  );

  @visibleForTesting
  static Future<Map<String, dynamic>?> Function()? primaryLatestLoaderOverride;

  @visibleForTesting
  static Future<List<Map<String, dynamic>>?> Function()?
  githubReleasesLoaderOverride;

  @visibleForTesting
  static Future<List<Map<String, dynamic>>?> Function()?
  cnbReleasesLoaderOverride;

  /// 测试时覆盖当前平台标识（`android` / `ios` / `macos` / `windows` / `linux`）。
  @visibleForTesting
  static String? platformOverride;

  /// 测试时覆盖当前已安装版本号。
  @visibleForTesting
  static String? currentVersionOverride;

  /// 当前运行平台标识。
  static String get currentPlatformKey {
    final override = platformOverride;
    if (override != null) return override.trim().toLowerCase();
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    return '';
  }

  Future<List<Map<String, dynamic>>?> _fetchReleaseList({bool force = false}) {
    final override = githubReleasesLoaderOverride;
    if (override != null) return override();
    final cached = _releaseCache;
    final fetchedAt = _releaseCacheAt;
    if (!force &&
        cached != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _releaseCacheTtl) {
      return Future<List<Map<String, dynamic>>?>.value(cached);
    }
    final running = _releaseListInFlight;
    if (running != null) return running;
    final future = _loadReleaseList();
    _releaseListInFlight = future;
    return future.whenComplete(() => _releaseListInFlight = null);
  }

  Future<List<Map<String, dynamic>>?> _loadReleaseList() async {
    try {
      final response = await _dio.get<String>(
        _releasesListApi,
        options: Options(responseType: ResponseType.plain),
      );
      if (response.statusCode != 200 || response.data == null) return null;
      final decoded = jsonDecode(response.data!);
      if (decoded is! List) return null;
      final releases = <Map<String, dynamic>>[
        for (final item in decoded)
          if (item is Map<String, dynamic>) item,
      ];
      _releaseCache = releases;
      _releaseCacheAt = DateTime.now();
      return releases;
    } catch (e) {
      _log.warning('Release 列表读取失败（沿用上一份缓存）: $e');
      return _releaseCache;
    }
  }

  /// 后端滥用标记轮询周期：低频读取后端监控状态（开销可忽略）
  static const Duration _abuseCheckInterval = Duration(seconds: 30);

  /// 防滥用滑动窗口：60 秒内查询次数超过阈值即禁用
  static const int _abuseWindowMs = 60000;
  static const int _abuseThreshold = 40;

  // ---- 运行时状态 ----

  final _log = AppLogger('update');
  late final Dio _dio;
  Timer? _abuseTimer;
  Timer? _updateTimer;
  bool _checking = false;

  /// 防滥用滑动窗口
  final List<int> _queryTimestamps = [];
  bool _abuseTriggered = false;

  /// 本进程内是否由 Release 停用开关拉起了禁用态
  /// （区分“Release 停用”与“滥用停用”，避免清除时误解除滥用禁用）
  bool _killSwitchActive = false;

  /// 已在本进程内被用户关闭过的开发者提醒 tag（不落盘：下次启动重新判定）
  final Set<String> _dismissedDeveloperTags = {};

  /// 已在本进程内被用户关闭过的广播 tag（不落盘：下次启动重新判定）
  final Set<String> _dismissedBroadcastTags = {};

  /// 上一次**明确**判定出的停用 tag（null = 明确无停用）。
  ///
  /// 用于网络抖动时保守沿用：探测结果为“未知”时不改动界面。
  String? _lastKillTag;

  /// checkReleaseNotices 并发保护（启动与每小时定时器可能撞车）
  Future<void>? _noticeInFlight;

  /// 全局禁用状态（static）：main.dart 监听后自动切换到禁用页
  static final ValueNotifier<bool> disabled = ValueNotifier<bool>(false);

  /// 当前应展示的全屏 Release 提示（null = 正常显示 App）
  ///
  /// - [NoticeKind.killSwitch]：停用页（红色，确认后退出程序）
  /// - [NoticeKind.developerNotice]：开发者提醒页（蓝色，确认后仅关闭）
  ///
  /// 与 [disabled] 分工：[disabled] 表示“App 被停用”，可由停用页、
  /// 客户端防滥用或后端滥用标记置真；本 notifier 只承载页面要渲染的
  /// Release 正文，停用页从它取 body。
  static final ValueNotifier<ReleaseNotice?> releaseNotice =
      ValueNotifier<ReleaseNotice?>(null);

  /// 自动检查（启动/每小时）发现新版本时的广播：主壳监听后弹出更新弹窗。
  /// 手动检查不写入（设置页自己处理 UI）。
  static final ValueNotifier<UpdateCheckResult?> updateFound =
      ValueNotifier<UpdateCheckResult?>(null);

  /// 预发行版本告警广播：当前版本 **高于** GitHub 最新 Release 时触发
  /// （即用户装的是开发者尚未正式发布的预览副本）。主壳监听后弹红色提示框。
  static final ValueNotifier<UpdateCheckResult?> preReleaseFound =
      ValueNotifier<UpdateCheckResult?>(null);

  /// 右上角通知广播：按发布时间最多同时展示三条，每条单独确认。
  static final ValueNotifier<List<ReleaseNotice>> broadcastNotices =
      ValueNotifier<List<ReleaseNotice>>(const []);

  /// 运行时完整版本号（如 108.1.0.100），未加载完成时为空字符串
  String _currentVersion = '';
  String get currentVersion => _currentVersion;

  /// 从 PackageInfo 解析完整版本号（避免 Android 四段版本重复拼 buildNumber）。
  Future<String> _resolveCurrentVersion() async {
    final info = await PackageInfo.fromPlatform();
    final version = info.version.trim();
    final build = info.buildNumber.trim();
    final hasFourSegments = version.split('.').length >= 4;
    return (build.isEmpty || hasFourSegments) ? version : '$version.$build';
  }

  /// 初始化：读取完整版本号 + 静默检查远程停用开关（不弹任何 UI）
  /// + 启动后端滥用标记轮询
  Future<void> init() async {
    await UiPrefsService.ensureLoaded();
    try {
      _currentVersion = await _resolveCurrentVersion();
      _log.info('当前应用版本: $_currentVersion');
    } catch (e) {
      _log.warning('读取应用版本失败: $e');
    }

    // 静默检查：开启程序时检查一次（发现更新时经 updateFound 广播弹窗）
    unawaited(checkForUpdate(silent: true));

    // Release 提示检查（停用页 / 开发者提醒）独立于 checkForUpdate 运行：
    // 即使检查更新因网络失败抛错，这里的结果依然能驱动界面。
    unawaited(checkReleaseNotices());

    // 之后每小时静默检查一次
    _updateTimer?.cancel();
    _updateTimer = Timer.periodic(const Duration(hours: 1), (_) {
      unawaited(checkForUpdate(silent: true));
      unawaited(checkReleaseNotices());
    });

    // 后端滥用标记轮询
    _abuseTimer?.cancel();
    _abuseTimer = Timer.periodic(_abuseCheckInterval, (_) => _checkAbuse());
  }

  /// 取消 [init] 建立的两个周期定时器并置空。
  ///
  /// 本服务是进程级单例，正常运行时不需要停止；该入口供测试收尾与
  /// 需要重置单例状态（热重启、集成测试）的场景使用。幂等：可重复调用。
  /// 取消后再次调用 [init] 会重新建立定时器。
  void cancelTimers() {
    _updateTimer?.cancel();
    _updateTimer = null;
    _abuseTimer?.cancel();
    _abuseTimer = null;
  }

  /// 上报一次成绩查询（供客户端防滥用滑动窗口统计）
  void reportQuery() {
    if (disabled.value || _abuseTriggered) return;
    // Flag-1067：客户端防滥用滑动窗口可被远程静默下线
    if (!FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1067AbuseGuard,
    )) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _queryTimestamps.add(now);
    while (_queryTimestamps.isNotEmpty &&
        now - _queryTimestamps.first > _abuseWindowMs) {
      _queryTimestamps.removeAt(0);
    }
    if (_queryTimestamps.length > _abuseThreshold) {
      _abuseTriggered = true;
      _log.warning('防滥用命中：60 秒内 ${_queryTimestamps.length} 次查询，禁用程序');
      disabled.value = true;
    }
  }

  /// 后端滥用标记轮询：读取后端监控状态中的滥用标记
  Future<void> _checkAbuse() async {
    if (disabled.value) return;
    // Flag-1067：后端滥用标记轮询同样受该开关控制
    if (!FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1067AbuseGuard,
    )) {
      return;
    }
    try {
      final token = ApiToken.value;
      final resp = await _dio.get<Map<String, dynamic>>(
        '${ApiPath.baseUrl}${ApiPath.monitorStatus}',
        options: token.isEmpty
            ? null
            : Options(headers: {ApiToken.headerName: token}),
      );
      if (resp.data?['query_abuse_detected'] == true) {
        disabled.value = true;
        _log.warning('后端检测到高频查询滥用，应用进入禁用状态');
      }
    } catch (_) {
      // 静默：后端未启动或网络异常时忽略
    }
  }

  /// 检查更新。手动调用方需处理 ok=false 时的用户提示。
  /// [silent] 为 true 时不打日志（启动时的静默检查）。
  /// [includePrerelease] 为空时读取 [checkBetaUpdatesEnabled]。
  Future<UpdateCheckResult> checkForUpdate({
    bool silent = false,
    bool? includePrerelease,
  }) async {
    // Flag-1060：检查更新可被远程静默下线（返回不可用，不打断调用方）
    if (!FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1060CheckUpdate,
    )) {
      return const UpdateCheckResult(ok: false, error: '检查更新当前不可用');
    }
    if (_checking) {
      return const UpdateCheckResult(ok: false, error: '正在检查中，请稍候');
    }
    final allowBeta = includePrerelease ?? checkBetaUpdatesEnabled;
    _checking = true;
    try {
      if (currentVersionOverride != null &&
          currentVersionOverride!.trim().isNotEmpty) {
        _currentVersion = currentVersionOverride!.trim();
      } else if (_currentVersion.isEmpty) {
        try {
          _currentVersion = await _resolveCurrentVersion();
        } catch (_) {}
      }

      Object? lastError;
      // 首次尝试 + 最多 3 次重试
      for (int attempt = 0; attempt <= _maxRetries; attempt++) {
        try {
          var source = '';
          List<Map<String, dynamic>>? fetchedReleases;
          Map<String, dynamic>? data;

          String? stableTag;
          var anyAppReleaseFound = false;
          if (allowBeta) {
            final results = await Future.wait<Object?>([
              _fetchPrimaryLatestUpdate().catchError((_) => null),
              _fetchCnbReleaseList(force: !silent).catchError((_) => null),
              _fetchReleaseList(force: !silent).catchError((_) => null),
            ]);
            final primary = results[0] as Map<String, dynamic>?;
            final cnbList = results[1] as List<Map<String, dynamic>>?;
            final ghList = results[2] as List<Map<String, dynamic>>?;
            if (primary == null && cnbList == null && ghList == null) {
              throw Exception('更新版本信息暂时不可用');
            }
            final mergedReleases = <Map<String, dynamic>>[
              ...?cnbList,
              ...?ghList,
            ];
            if (mergedReleases.isNotEmpty) {
              fetchedReleases = mergedReleases;
            }
            anyAppReleaseFound =
                _pickBestReleaseCandidate(
                  primary: primary,
                  cnbReleases: cnbList,
                  githubReleases: ghList,
                  allowPrerelease: true,
                ) !=
                null;
            // 从同一批结果筛选本平台正式版，避免较新的测试包或其它平台包掩盖本机状态。
            final stable = _pickBestReleaseCandidate(
              primary: primary,
              cnbReleases: cnbList,
              githubReleases: ghList,
              allowPrerelease: false,
              requirePlatformAsset: true,
            );
            stableTag = stable?.data['tag_name'] as String?;
            final picked = _pickBestReleaseCandidate(
              primary: primary,
              cnbReleases: cnbList,
              githubReleases: ghList,
              allowPrerelease: true,
              requirePlatformAsset: true,
            );
            if (picked != null) {
              data = picked.data;
              source = picked.source;
            }
          } else {
            // 1) 直接检测 CNB 最新正式版 Release（仅选取包含本平台安装包的发布）
            final cnbList = await _fetchCnbReleaseList(force: !silent);
            if (cnbList != null && cnbList.isNotEmpty) {
              fetchedReleases = cnbList;
              anyAppReleaseFound =
                  anyAppReleaseFound ||
                  _pickBestReleaseCandidate(
                        cnbReleases: cnbList,
                        allowPrerelease: false,
                      ) !=
                      null;
              final picked = _pickBestReleaseCandidate(
                cnbReleases: cnbList,
                allowPrerelease: false,
                requirePlatformAsset: true,
              );
              if (picked != null) {
                data = picked.data;
                source = picked.source;
              }
            }

            // 2) 兜底：CNB 不可达或暂无本平台正式版时，依次尝试主通道元数据与 GitHub Releases
            if (data == null) {
              final primary = await _fetchPrimaryLatestUpdate();
              if (primary != null) {
                anyAppReleaseFound =
                    anyAppReleaseFound ||
                    _pickBestReleaseCandidate(
                          primary: primary,
                          allowPrerelease: false,
                        ) !=
                        null;
                final picked = _pickBestReleaseCandidate(
                  primary: primary,
                  allowPrerelease: false,
                  requirePlatformAsset: true,
                );
                if (picked != null) {
                  data = picked.data;
                  source = picked.source;
                }
              }
            }

            if (data == null) {
              final releases = await _fetchReleaseList(force: !silent);
              if (cnbList == null && releases == null) {
                throw Exception('更新版本信息暂时不可用');
              }
              if (releases != null && releases.isNotEmpty) {
                fetchedReleases = <Map<String, dynamic>>[
                  ...?fetchedReleases,
                  ...releases,
                ];
                anyAppReleaseFound =
                    anyAppReleaseFound ||
                    _pickBestReleaseCandidate(
                          githubReleases: releases,
                          allowPrerelease: false,
                        ) !=
                        null;
                final picked = _pickBestReleaseCandidate(
                  githubReleases: releases,
                  allowPrerelease: false,
                  requirePlatformAsset: true,
                );
                if (picked != null) {
                  data = picked.data;
                  source = picked.source;
                }
              } else if ((cnbList?.isEmpty ?? true) &&
                  (releases?.isEmpty ?? true)) {
                return const UpdateCheckResult(ok: false, error: '仓库暂未发布任何版本');
              }
            }
          }
          if (data == null) {
            // 仓库已有发布版本，但尚未提供当前平台的安装包：静默视作暂无可用更新，不弹更新。
            if (anyAppReleaseFound) {
              updateAvailable.value = false;
              _log.info('当前平台（$currentPlatformKey）暂无对应新版本安装包，跳过更新提示');
              return const UpdateCheckResult(ok: true, hasUpdate: false);
            }
            return UpdateCheckResult(
              ok: false,
              error: allowBeta ? '未找到可用应用版本' : '未找到正式应用版本',
            );
          }

          final tag = data['tag_name'] as String? ?? '';
          if (tag.isEmpty) {
            return const UpdateCheckResult(ok: false, error: '未获取到版本号');
          }
          final itemIsPre =
              data['prerelease'] == true || data['is_prerelease'] == true;
          final latestVersion = _displayVersionForTag(
            tag,
            isPrerelease: itemIsPre,
          );
          final releaseNotes = (data['body'] as String? ?? '').trim();
          final assets = <ReleaseAsset>[
            for (final raw in (data['assets'] as List<Object?>? ?? const []))
              if (raw is Map<String, dynamic>)
                if ((raw['browser_download_url'] ?? '').toString().isNotEmpty)
                  () {
                    final assetName = (raw['name'] ?? '').toString();
                    final primaryUrl = (raw['browser_download_url'] ?? '')
                        .toString();
                    final fallbacks = <String>[];
                    final explicitFallback =
                        (raw['fallback_download_url'] ?? '').toString().trim();
                    if (explicitFallback.isNotEmpty &&
                        explicitFallback != primaryUrl) {
                      fallbacks.add(explicitFallback);
                    }
                    // 国内源资产自动补充 GitHub Release 同名资产作为国际兜底下载地址
                    if ((source == '国内源' || source == '国内源（CNB）') &&
                        assetName.isNotEmpty &&
                        !primaryUrl.contains('github.com')) {
                      final ghUrl =
                          '$repoUrl/releases/download/$tag/$assetName';
                      if (!fallbacks.contains(ghUrl)) {
                        fallbacks.add(ghUrl);
                      }
                    }
                    return ReleaseAsset(
                      name: assetName,
                      url: primaryUrl,
                      size: (raw['size'] is int) ? raw['size'] as int : 0,
                      digest: (raw['digest'] ?? '').toString(),
                      fallbackUrls: fallbacks,
                    );
                  }(),
          ];

          // 解析发布包签名清单（若发布者附带）。解析失败不阻断检查更新，
          // 但会导致后续安装时无法校验 → 自动安装被拒绝。
          // 同平台可能同时发布 zip 与 dmg，故收全部清单，安装时按资产名精确匹配。
          final manifests = UpdateVerifier.parseManifests(releaseNotes);
          if (manifests.isEmpty) {
            _log.warning('该 Release 未附带本平台签名清单，自动安装将被拒绝');
          }

          // 远程停用开关：统一交给 [checkReleaseNotices] 按 tag 精确判定，
          // 这里不再自己比 tag，避免同一 tag 两套判断互相打架。
          if (isKillSwitchTag(tag)) {
            await checkReleaseNotices();
            if (disabled.value) {
              _log.warning('命中远程停用开关（$tag），应用进入禁用状态');
              return const UpdateCheckResult(ok: false, error: '当前版本已被停用');
            }
            return UpdateCheckResult(ok: true, latestVersion: latestVersion);
          }

          // 114 号段是“通知广播”专用通道（513/514/515 走全屏页，其余走上
          // 右上角提示卡）。这类 tag 绝不参与版本比较：既不弹更新弹窗，
          // 也不弹预发行告警，避免一条通知把所有人的更新提示顶掉。
          // 判定只认首段，`108.1.0.114` 这类末位 114 仍照常检查更新。
          if (isNoticeSeriesTag(tag)) {
            _log.info('Release $tag 属于通知号段，跳过版本比较');
            unawaited(checkReleaseNotices());
            return UpdateCheckResult(
              ok: true,
              latestVersion: latestVersion,
              releaseNotes: releaseNotes,
              assets: assets,
              manifests: manifests,
            );
          }

          // control-v* 是独立的“远程功能开关”频道，由后端拉取并验签；
          // 前端只负责把它排除在版本比较之外。
          if (isGateConfigTag(tag) || isCurriculaAssetTag(tag)) {
            _log.info('Release $tag 属于非应用发布号段，跳过版本比较');
            return UpdateCheckResult(
              ok: true,
              latestVersion: latestVersion,
              releaseNotes: releaseNotes,
              assets: assets,
              manifests: manifests,
            );
          }

          // 所有端统一校验是否存在当前平台对应的安装包；缺失时不弹更新与预发行告警。
          final platformAssetAvailable = pickPlatformAsset(assets) != null;
          final hasUpdate =
              platformAssetAvailable &&
              _isNewer(latestVersion, _currentVersion);
          // 反向比较：当前版本比本平台最新正式版还新 → 预发行（预览）副本
          final isPreRelease =
              platformAssetAvailable &&
              _isNewer(_currentVersion, latestVersion);

          // 提取当前版本更新日志：若当前版本与最新发布版本一致，直接复用最新日志；
          // 否则尝试从已拉取的 Release 列表中按当前版本号精确查找。
          var currentReleaseNotes = '';
          var currentNotesVersion = '';
          final normCurrent = _normalizeVersion(_currentVersion);
          if (normCurrent.isNotEmpty &&
              _normalizeVersion(latestVersion) == normCurrent) {
            currentReleaseNotes = releaseNotes;
            currentNotesVersion = normCurrent;
          } else if (normCurrent.isNotEmpty && fetchedReleases != null) {
            for (final item in fetchedReleases) {
              final itemTag = (item['tag_name'] ?? '').toString();
              if (_normalizeVersion(itemTag) == normCurrent) {
                currentReleaseNotes = (item['body'] as String? ?? '').trim();
                currentNotesVersion = normCurrent;
                break;
              }
            }
          }
          if (currentReleaseNotes.isEmpty &&
              !hasUpdate &&
              releaseNotes.isNotEmpty) {
            currentReleaseNotes = releaseNotes;
            currentNotesVersion = _normalizeVersion(latestVersion);
          }

          final result = UpdateCheckResult(
            ok: true,
            hasUpdate: hasUpdate,
            latestVersion: latestVersion,
            releaseNotes: releaseNotes,
            assets: assets,
            manifests: manifests,
            source: source,
            isPrerelease: itemIsPre,
            currentReleaseNotes: currentReleaseNotes,
            currentNotesVersion: currentNotesVersion,
          );
          if (!itemIsPre) {
            isBetaBuild.value = isPreRelease;
          } else if (stableTag != null) {
            isBetaBuild.value = _isNewer(
              _currentVersion,
              _displayVersionForTag(stableTag, isPrerelease: false),
            );
          }
          updateAvailable.value = hasUpdate;
          if (hasUpdate) {
            _log.info('发现新版本: $latestVersion（当前 $_currentVersion，来源=$source）');
            if (silent) updateFound.value = result;
          } else if (isPreRelease) {
            _log.info(
              '当前版本 $_currentVersion 高于最新 Release $latestVersion，'
              '判定为预发行版本（来源=$source）',
            );
            if (silent) preReleaseFound.value = result;
          } else if (!silent) {
            _log.info('当前已是最新版本 $_currentVersion（来源=$source）');
          }
          return result;
        } catch (e) {
          lastError = e;
          if (!silent) _log.warning('检查更新失败（第 ${attempt + 1} 次）: $e');
          if (attempt < _maxRetries) {
            await Future.delayed(_retryDelay);
          }
        }
      }
      return UpdateCheckResult(
        ok: false,
        error: '网络异常（已重试 $_maxRetries 次）: $lastError',
      );
    } finally {
      _checking = false;
    }
  }

  // ---- Release 提示（停用页 / 开发者提醒）----

  /// 是否为停用类 tag
  static bool isKillSwitchTag(String tag) {
    final t = tag.trim();
    return t == killSwitchVersion || t == killSwitchVersionFallback;
  }

  /// 是否属于通知广播号段（首段为 114，如 `114.100`）。
  ///
  /// 判定只看**首段**：`108.1.0.114` 的 114 在末位，不属于号段，
  /// 仍需照常当作版本号参与检查更新。
  static bool isNoticeSeriesTag(String tag) {
    final t = tag.trim().replaceFirst(RegExp(r'^[vV]'), '');
    if (t.isEmpty) return false;
    final head = t.split('.').first;
    return head == noticeSeriesPrefix;
  }

  /// 号段内但未被专用页面占用的 tag（走右上角提示卡）
  static bool isBroadcastTag(String tag) {
    final t = tag.trim();
    if (!isNoticeSeriesTag(t)) return false;
    return !reservedNoticeTags.contains(t);
  }

  /// 是否为远程功能开关指令 tag（`control-v<rev>`）。
  ///
  /// 该号段由后端消费，前端只负责把它挡在版本比较之外。
  static bool isGateConfigTag(String tag) {
    return tag.trim().startsWith(gateConfigPrefix);
  }

  /// 是否为培养方案静态附件 Release tag（`curricula-*`）。
  static bool isCurriculaAssetTag(String tag) {
    return tag.trim().toLowerCase().startsWith(curriculaAssetPrefix);
  }

  /// 关闭开发者提醒页：仅清空提示状态，回到 AppNavigation，不退出软件。
  ///
  /// [disabled] 保持 false —— 提醒页从不让 App 进入禁用态。
  static void dismissDeveloperNotice() {
    final notice = releaseNotice.value;
    if (notice == null || notice.kind != NoticeKind.developerNotice) return;
    _instance._dismissedDeveloperTags.add(notice.tag);
    unawaited(
      UiPrefsService.dismissPermanently(_noticeDismissKey('blue', notice.tag)),
    );
    releaseNotice.value = null;
    _instance._log.info('开发者提醒已关闭: ${notice.tag}');
  }

  /// 关闭右上角通知广播卡片，并记住本次确认直到通知被撤回。
  static void dismissBroadcast(ReleaseNotice notice) {
    _instance._dismissedBroadcastTags.add(notice.tag);
    unawaited(
      UiPrefsService.dismissPermanently(
        _noticeDismissKey('broadcast', notice.tag),
      ),
    );
    broadcastNotices.value = List<ReleaseNotice>.unmodifiable(
      broadcastNotices.value.where((item) => item.tag != notice.tag),
    );
    _instance._log.info('通知广播已关闭: ${notice.tag}');
  }

  static String _noticeDismissKey(String kind, String tag) =>
      'release_notice_$kind:${tag.trim()}';

  /// 清除停用态（开发者后门 / 外部调用）：同时复位 disabled 与提示记录。
  ///
  /// 这是人为的应急出口，故**强制**回到可用状态（与旧后门行为一致）；
  /// 自动流程不使用它 —— 自动解除只走 [_clearKillSwitch]，不会误解除滥用禁用。
  static void clearKillSwitchNotice() {
    final service = _instance;
    final notice = releaseNotice.value;
    if (notice != null && notice.kind == NoticeKind.killSwitch) {
      releaseNotice.value = null;
    }
    service._killSwitchActive = false;
    disabled.value = false;
    service._log.info('停用态已被手动清除');
  }

  /// 逐个 tag 请求 `/releases/tags/<tag>`，据此决定是否展示提示页。
  ///
  /// 删除语义：
  /// - **404** → 该 tag 已被删除（确定结果），本次启动不再因它弹任何东西
  /// - **200** → 存在，body 可为空（空则页面用兜底文案）
  /// - 其他错误（限流 403 / 超时 / 被劫持）→ 未知，**保守处理**：
  ///   不认定删除，也不改变上次已确定的界面状态，避免网络抖动闪红屏
  ///
  /// 本方法不落盘任何“已禁用”状态，每次启动都实时判定，删除即恢复正常。
  Future<void> checkReleaseNotices() {
    // 串行化：启动与每小时定时器可能同时触发，复用同一个在途请求
    final inFlight = _noticeInFlight;
    if (inFlight != null) return inFlight;
    final future = _runReleaseNoticeCheck();
    _noticeInFlight = future;
    return future.whenComplete(() => _noticeInFlight = null);
  }

  @visibleForTesting
  void setCurrentVersionForTesting(String version) {
    _currentVersion = version;
  }

  /// 确保已解析当前应用版本号（无异常安全读取）。
  Future<String> ensureCurrentVersion() async {
    if (_currentVersion.isNotEmpty) return _currentVersion;
    try {
      _currentVersion = await _resolveCurrentVersion();
    } catch (_) {}
    return _currentVersion;
  }

  /// 拉取并轻校验主通道更新元数据。
  ///
  /// 仅当 `tag_name` 非空、属于正式版本号、且附带的任何签名清单均能通过内置公钥校验时返回；
  /// 否则返回 null 让调用方回退到 GitHub Releases。
  Future<Map<String, dynamic>?> _fetchPrimaryLatestUpdate() async {
    final override = primaryLatestLoaderOverride;
    final latest = override != null
        ? await override()
        : await TelemetryChannel.fetchLatestManifest();
    if (latest == null) return null;
    final tag = (latest['tag_name'] ?? '').toString().trim();
    if (tag.isEmpty || !_isAppReleaseTag(tag)) {
      return null;
    }
    final body = (latest['body'] ?? '').toString();
    // 优先校验本平台清单；若本平台暂未发布独立清单（如移动/桌面版本分开发布），
    // 仍须对其余平台清单逐一做 Ed25519 验签（fail-closed），确保国内源元数据未被篡改。
    var manifests = UpdateVerifier.parseManifests(body);
    if (manifests.isEmpty) {
      manifests = <SignedManifest>[
        for (final plat in const ['android', 'macos', 'windows'])
          ...UpdateVerifier.parseManifests(body, platformTagOverride: plat),
      ];
    }
    if (manifests.isNotEmpty) {
      for (final m in manifests) {
        final res = await UpdateVerifier.verify(m);
        if (!res.ok) {
          _log.warning('主通道更新清单（${m.platform}/${m.file}）签名校验未通过，回退国际源');
          return null;
        }
      }
    }
    return latest;
  }

  static bool _isAppReleaseTag(String tag) {
    final clean = tag.trim();
    if (clean.isEmpty) return false;
    if (isKillSwitchTag(clean) ||
        isNoticeSeriesTag(clean) ||
        isGateConfigTag(clean) ||
        isCurriculaAssetTag(clean)) {
      return false;
    }
    final norm = _normalizeVersion(clean);
    return norm.isNotEmpty && RegExp(r'^\d').hasMatch(norm);
  }

  static bool _hasPrereleaseSuffix(String tag) {
    var clean = tag.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1);
    }
    return clean.contains('-');
  }

  static String _displayVersionForTag(String tag, {bool isPrerelease = false}) {
    var clean = tag.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1);
    }
    if ((isPrerelease || _hasPrereleaseSuffix(clean)) && clean.contains('-')) {
      final plus = clean.indexOf('+');
      return plus >= 0 ? clean.substring(0, plus) : clean;
    }
    return _normalizeVersion(clean);
  }

  static int _compareReleaseCandidates({
    required String aTag,
    required bool aPre,
    required String bTag,
    required bool bPre,
  }) {
    final aSegs = _parseSegments(aTag);
    final bSegs = _parseSegments(bTag);
    final len = aSegs.length > bSegs.length ? aSegs.length : bSegs.length;
    for (int i = 0; i < len; i++) {
      final av = i < aSegs.length ? aSegs[i] : 0;
      final bv = i < bSegs.length ? bSegs[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }
    final aIsPre = aPre || _hasPrereleaseSuffix(aTag);
    final bIsPre = bPre || _hasPrereleaseSuffix(bTag);
    if (aIsPre != bIsPre) {
      return aIsPre ? -1 : 1;
    }
    if (!aIsPre) return 0;
    return _prereleaseSuffix(aTag).compareTo(_prereleaseSuffix(bTag));
  }

  static String _prereleaseSuffix(String tag) {
    final clean = _displayVersionForTag(tag, isPrerelease: true);
    final dash = clean.indexOf('-');
    return dash >= 0 ? clean.substring(dash + 1).toLowerCase() : '';
  }

  /// 判断原始 Release map 的 `assets` 是否包含指定平台（默认当前平台）的安装包。
  static bool releaseHasPlatformAsset(
    Map<String, dynamic> release, {
    String? platform,
  }) {
    final rawAssets = release['assets'];
    if (rawAssets is! List || rawAssets.isEmpty) return false;
    final parsed = <ReleaseAsset>[
      for (final raw in rawAssets)
        if (raw is Map<String, dynamic>)
          if ((raw['browser_download_url'] ?? '').toString().isNotEmpty)
            ReleaseAsset(
              name: (raw['name'] ?? '').toString(),
              url: (raw['browser_download_url'] ?? '').toString(),
              size: (raw['size'] is int) ? raw['size'] as int : 0,
            ),
    ];
    return pickPlatformAssetFor(parsed, platform: platform) != null;
  }

  static ({Map<String, dynamic> data, String source})?
  _pickBestReleaseCandidate({
    Map<String, dynamic>? primary,
    List<Map<String, dynamic>>? cnbReleases,
    List<Map<String, dynamic>>? githubReleases,
    required bool allowPrerelease,
    bool requirePlatformAsset = false,
    String? platform,
  }) {
    final candidates =
        <({Map<String, dynamic> data, String source, int rank})>[];

    void addList(List<Map<String, dynamic>>? list, String source, int rank) {
      if (list == null) return;
      for (final item in list) {
        final tag = (item['tag_name'] ?? '').toString().trim();
        final isDraft = item['draft'] == true || item['is_draft'] == true;
        final isPre =
            item['prerelease'] == true || item['is_prerelease'] == true;
        if (isDraft || (!allowPrerelease && isPre) || !_isAppReleaseTag(tag)) {
          continue;
        }
        if (requirePlatformAsset &&
            !releaseHasPlatformAsset(item, platform: platform)) {
          continue;
        }
        candidates.add((data: item, source: source, rank: rank));
      }
    }

    if (primary != null) {
      final tag = (primary['tag_name'] ?? '').toString().trim();
      final isPre =
          primary['prerelease'] == true || primary['is_prerelease'] == true;
      if ((allowPrerelease || !isPre) &&
          _isAppReleaseTag(tag) &&
          (!requirePlatformAsset ||
              releaseHasPlatformAsset(primary, platform: platform))) {
        candidates.add((data: primary, source: '国内源', rank: 2));
      }
    }
    addList(cnbReleases, '国内源（CNB）', 1);
    addList(githubReleases, '国际源（GitHub）', 0);

    if (candidates.isEmpty) return null;
    var best = candidates.first;
    for (final c in candidates.skip(1)) {
      final cmp = _compareReleaseCandidates(
        aTag: (c.data['tag_name'] ?? '').toString(),
        aPre: c.data['prerelease'] == true || c.data['is_prerelease'] == true,
        bTag: (best.data['tag_name'] ?? '').toString(),
        bPre:
            best.data['prerelease'] == true ||
            best.data['is_prerelease'] == true,
      );
      if (cmp > 0 || (cmp == 0 && c.rank > best.rank)) {
        best = c;
      }
    }
    return (data: best.data, source: best.source);
  }

  /// 从 CNB Releases 页面 HTML（`__NEXT_DATA__`）解析 Release 列表，含 `is_prerelease` 标记与附件。
  @visibleForTesting
  static List<Map<String, dynamic>> parseReleasesFromCnbHtml(String html) {
    final match = RegExp(
      r'''<script[^>]*id=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)</script>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (match == null) return const [];
    final rawJson = match.group(1)?.trim() ?? '';
    if (rawJson.isEmpty) return const [];
    try {
      final decoded = jsonDecode(rawJson);
      final rawList = _findCnbReleaseList(decoded);
      if (rawList == null) return const [];
      final normalized = <Map<String, dynamic>>[];
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final item = raw.map((k, v) => MapEntry(k.toString(), v));
        final tagRef = (item['tag_ref'] ?? item['tag_name'] ?? '')
            .toString()
            .trim();
        final tag = tagRef.startsWith('refs/tags/')
            ? tagRef.substring('refs/tags/'.length).trim()
            : (tagRef.isNotEmpty
                  ? tagRef
                  : (item['title'] ?? item['name'] ?? '').toString().trim());
        if (tag.isEmpty) continue;
        final rawAssets = item['assets'];
        final assets = <Map<String, dynamic>>[];
        if (rawAssets is List) {
          for (final asset in rawAssets) {
            if (asset is! Map) continue;
            final name = (asset['name'] ?? '').toString().trim();
            final path = (asset['path'] ?? '').toString().trim();
            final directUrl = (asset['browser_download_url'] ?? '')
                .toString()
                .trim();
            final url = directUrl.isNotEmpty
                ? directUrl
                : (path.isNotEmpty
                      ? (path.startsWith('http')
                            ? path
                            : '$cnbMirrorOrigin$path')
                      : buildCnbMirrorDownloadUrl(tag, name));
            if (name.isEmpty && url.isEmpty) continue;
            final hashValue = (asset['hash_value'] ?? '').toString().trim();
            final size = asset['size_in_byte'] is int
                ? asset['size_in_byte'] as int
                : (asset['size'] is int ? asset['size'] as int : 0);
            assets.add(<String, dynamic>{
              'name': name,
              'browser_download_url': url,
              'size': size,
              'digest': hashValue.isNotEmpty ? 'sha256:$hashValue' : '',
            });
          }
        }
        normalized.add(<String, dynamic>{
          'tag_name': tag,
          'name': (item['title'] ?? item['name'] ?? tag).toString(),
          'body': (item['body'] ?? '').toString(),
          'prerelease':
              item['is_prerelease'] == true || item['prerelease'] == true,
          'draft': item['is_draft'] == true || item['draft'] == true,
          'published_at': (item['published_at'] ?? '').toString(),
          'assets': assets,
        });
      }
      return normalized;
    } catch (_) {
      return const [];
    }
  }

  static List<dynamic>? _findCnbReleaseList(dynamic node) {
    if (node is Map) {
      // 优先命中 releases.list.data.releases
      final releases = node['releases'];
      if (releases is List &&
          releases.isNotEmpty &&
          releases.first is Map &&
          (releases.first as Map).containsKey('is_prerelease')) {
        return releases;
      }
      for (final value in node.values) {
        final found = _findCnbReleaseList(value);
        if (found != null) return found;
      }
    } else if (node is List) {
      if (node.isNotEmpty &&
          node.first is Map &&
          (node.first as Map).containsKey('is_prerelease')) {
        return node;
      }
      for (final item in node) {
        final found = _findCnbReleaseList(item);
        if (found != null) return found;
      }
    }
    return null;
  }

  Future<List<Map<String, dynamic>>?> _fetchCnbReleaseList({
    bool force = false,
  }) {
    final override = cnbReleasesLoaderOverride;
    if (override != null) return override();
    final cached = _cnbReleaseCache;
    final fetchedAt = _cnbReleaseCacheAt;
    if (!force &&
        cached != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _releaseCacheTtl) {
      return Future<List<Map<String, dynamic>>?>.value(cached);
    }
    final running = _cnbReleaseListInFlight;
    if (running != null) return running;
    final future = _loadCnbReleaseList();
    _cnbReleaseListInFlight = future;
    return future.whenComplete(() => _cnbReleaseListInFlight = null);
  }

  Future<List<Map<String, dynamic>>?> _loadCnbReleaseList() async {
    try {
      final response = await _dio.get<String>(
        cnbMirrorReleasesUrl,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 12),
          sendTimeout: const Duration(seconds: 12),
          headers: const <String, String>{
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'User-Agent':
                'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
                'AppleWebKit/537.36 (KHTML, like Gecko) '
                'Chrome/131.0.0.0 Safari/537.36',
          },
        ),
      );
      if (response.statusCode != 200 || response.data == null) {
        return _cnbReleaseCache;
      }
      final parsed = parseReleasesFromCnbHtml(response.data!);
      if (parsed.isEmpty) return _cnbReleaseCache;
      _cnbReleaseCache = parsed;
      _cnbReleaseCacheAt = DateTime.now();
      return parsed;
    } catch (e) {
      _log.warning('CNB Release 列表读取失败: $e');
      return _cnbReleaseCache;
    }
  }

  @visibleForTesting
  static Future<String?> Function()? androidMirrorUrlLoaderOverride;

  /// 按版本号与资产名拼接 CNB 国内源 Release 下载链接。
  static String buildCnbMirrorDownloadUrl(String tag, String assetName) {
    final cleanTag = tag.trim();
    final cleanAsset = assetName.trim();
    return '$cnbMirrorOrigin$cnbMirrorDownloadPrefix$cleanTag/$cleanAsset';
  }

  /// 从 CNB Releases 页面 HTML 中解析版本号最高的 Android APK 下载链接。
  @visibleForTesting
  static String? parseLatestAndroidApkFromCnbHtml(String html) {
    final pattern = RegExp(
      r'/Roaming593/GradeMonitor/-/releases/download/([^/"\s<>?#]+)/([^/"\s<>?#]+\.apk)',
      caseSensitive: false,
    );
    String? bestTag;
    String? bestVersion;
    String? bestFile;
    for (final match in pattern.allMatches(html)) {
      final rawTag = Uri.decodeComponent(match.group(1) ?? '').trim();
      final rawFile = Uri.decodeComponent(match.group(2) ?? '').trim();
      if (rawTag.isEmpty || rawFile.isEmpty) continue;
      if (isKillSwitchTag(rawTag) ||
          isNoticeSeriesTag(rawTag) ||
          isGateConfigTag(rawTag) ||
          isCurriculaAssetTag(rawTag)) {
        continue;
      }
      final norm = _normalizeVersion(rawTag);
      if (norm.isEmpty || !RegExp(r'^\d').hasMatch(norm)) continue;
      if (bestVersion == null || _isNewer(norm, bestVersion)) {
        bestTag = rawTag;
        bestVersion = norm;
        bestFile = rawFile;
      }
    }
    if (bestTag == null || bestFile == null) return null;
    return buildCnbMirrorDownloadUrl(bestTag, bestFile);
  }

  /// 从 Release 列表挑选版本号最高且包含 `.apk` 资产的正式版本，推导 CNB 国内源链接。
  @visibleForTesting
  static Future<String?> resolveAndroidMirrorUrlFromReleases(
    List<Map<String, dynamic>> releases,
  ) async {
    String? bestVersion;
    String? bestUrl;
    for (final item in releases) {
      final tag = (item['tag_name'] ?? '').toString().trim();
      final isPre = item['prerelease'] == true || item['draft'] == true;
      if (tag.isEmpty ||
          isPre ||
          isKillSwitchTag(tag) ||
          isNoticeSeriesTag(tag) ||
          isGateConfigTag(tag) ||
          isCurriculaAssetTag(tag)) {
        continue;
      }
      final rawAssets = item['assets'];
      if (rawAssets is! List) continue;
      String? apkName;
      for (final raw in rawAssets) {
        if (raw is! Map) continue;
        final name = (raw['name'] ?? '').toString().trim();
        if (name.toLowerCase().endsWith('.apk')) {
          apkName = name;
          break;
        }
      }
      if (apkName == null) continue;

      final body = (item['body'] ?? '').toString();
      final androidManifests = UpdateVerifier.parseManifests(
        body,
        platformTagOverride: 'android',
      );
      var manifestOk = true;
      for (final m in androidManifests) {
        final res = await UpdateVerifier.verify(m);
        if (!res.ok) {
          manifestOk = false;
          break;
        }
      }
      if (!manifestOk) continue;

      final norm = _normalizeVersion(tag);
      if (bestVersion == null || _isNewer(norm, bestVersion)) {
        bestVersion = norm;
        bestUrl = buildCnbMirrorDownloadUrl(tag, apkName);
      }
    }
    return bestUrl;
  }

  Future<String?> _fetchAndroidMirrorUrlFromCnb() async {
    try {
      final response = await _dio.get<String>(
        cnbMirrorReleasesUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: const <String, String>{
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'User-Agent':
                'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
                'AppleWebKit/537.36 (KHTML, like Gecko) '
                'Chrome/131.0.0.0 Safari/537.36',
          },
        ),
      );
      if (response.statusCode != 200 || response.data == null) return null;
      return parseLatestAndroidApkFromCnbHtml(response.data!);
    } catch (e) {
      _log.warning('从 CNB 发布页解析 Android 国内源下载链接失败: $e');
      return null;
    }
  }

  /// 获取最新版本 Android APK 的国内源下载链接。
  ///
  /// 三级兜底链路：
  /// 1) 直连 CNB 发布页解析最新正式版 `.apk` 下载地址（优先）；
  /// 2) 主通道 latest.json（经 Ed25519 验签）；
  /// 3) GitHub Releases 列表挑选最新含 `.apk` 的正式版并映射到 CNB 国内源地址。
  Future<String?> fetchLatestAndroidMirrorUrl() async {
    final override = androidMirrorUrlLoaderOverride;
    if (override != null) return override();

    final cached = _androidMirrorUrlCache;
    final cachedAt = _androidMirrorUrlCacheAt;
    if (cached != null &&
        cached.isNotEmpty &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _releaseCacheTtl) {
      return cached;
    }

    String? cacheAndReturn(String url) {
      _androidMirrorUrlCache = url;
      _androidMirrorUrlCacheAt = DateTime.now();
      return url;
    }

    // 1) 直连 CNB 国内发布页解析最新正式版 Android APK 链接
    try {
      final cnbReleases = await _fetchCnbReleaseList();
      if (cnbReleases != null && cnbReleases.isNotEmpty) {
        final derived = await resolveAndroidMirrorUrlFromReleases(cnbReleases);
        if (derived != null && derived.isNotEmpty) {
          return cacheAndReturn(derived);
        }
      }
    } catch (e) {
      _log.warning('从 CNB Release 列表解析 Android 国内源下载链接失败: $e');
    }
    final cnbUrl = await _fetchAndroidMirrorUrlFromCnb();
    if (cnbUrl != null && cnbUrl.isNotEmpty) {
      return cacheAndReturn(cnbUrl);
    }

    // 2) 主通道 latest.json（已配置扩展通道且含 Android 资产时作为兜底）
    try {
      final latest = await _fetchPrimaryLatestUpdate();
      if (latest != null) {
        final body = (latest['body'] ?? '').toString();
        final androidManifests = UpdateVerifier.parseManifests(
          body,
          platformTagOverride: 'android',
        );
        var manifestOk = true;
        for (final m in androidManifests) {
          final res = await UpdateVerifier.verify(m);
          if (!res.ok) {
            _log.warning('Android 国内源更新清单（${m.file}）签名校验未通过');
            manifestOk = false;
            break;
          }
        }
        final rawAssets = latest['assets'];
        if (manifestOk && rawAssets is List) {
          for (final raw in rawAssets) {
            if (raw is! Map) continue;
            final name = (raw['name'] ?? '').toString().trim().toLowerCase();
            final url = (raw['browser_download_url'] ?? '').toString().trim();
            if (name.endsWith('.apk') && url.startsWith('https://')) {
              return cacheAndReturn(url);
            }
          }
        }
      }
    } catch (e) {
      _log.warning('主通道获取 Android 国内源下载链接失败: $e');
    }

    // 3) 兜底：从 GitHub Releases 找到最新含 APK 的正式版本，映射到 CNB 国内源链接
    try {
      final releases = await _fetchReleaseList();
      if (releases != null && releases.isNotEmpty) {
        final derived = await resolveAndroidMirrorUrlFromReleases(releases);
        if (derived != null && derived.isNotEmpty) {
          return cacheAndReturn(derived);
        }
      }
    } catch (e) {
      _log.warning('从 GitHub Releases 推导 Android 国内源下载链接失败: $e');
    }

    return null;
  }

  bool _gateEnabled(String flagId) {
    if (FeatureGateService.instance.loaded) {
      return FeatureGateService.instance.isEnabled(flagId);
    }
    return FeatureGatesStorage.gateEnabled(flagId);
  }

  Future<void> _runReleaseNoticeCheck() async {
    try {
      await FeatureGateService.instance.ensureLoaded(force: true);
      List<_NoticeCandidate>? candidates;

      // 1) 主通道：加密配置（与开关拉取共用同一份缓存）
      final snapshot = await TelemetryChannel.fetchTelemetry();
      if (snapshot != null) {
        candidates = <_NoticeCandidate>[
          for (final item in snapshot.notices)
            _NoticeCandidate(
              tag: item.tag,
              title: item.title,
              body: item.body,
              kindHint: item.kind,
            ),
        ];
      } else {
        // Flag-1068：关闭后不再通过 GitHub 获取除检查更新外的远程内容
        if (!_gateEnabled(FeatureGateService.flag1068GithubContent)) {
          return;
        }
        // 2) 兜底通道：GitHub Releases（过渡期兼容）
        final releases = await _fetchReleaseList();
        if (releases == null) return; // 双源均网络失败：保守地保持现状
        candidates = <_NoticeCandidate>[
          for (final raw in releases)
            _NoticeCandidate(
              tag: (raw['tag_name'] ?? '').toString(),
              title: (raw['name'] ?? '').toString().trim(),
              body: (raw['body'] ?? '').toString().trim(),
            ),
        ];
      }

      final probes = await Future.wait([
        _probeNoticeCandidate(candidates, killSwitchVersion, kind: 'red'),
        _probeNoticeCandidate(
          candidates,
          killSwitchVersionFallback,
          kind: 'red',
        ),
        _probeNoticeCandidate(candidates, developerNoticeVersion, kind: 'blue'),
        _probeNoticeCandidate(
          candidates,
          legacyBroadcastDisableVersion,
          kind: 'disable114',
        ),
      ]);
      final primary = probes[0];
      final fallback = probes[1];
      final developer = probes[2];
      final legacyDisable = probes[3];

      // 1) 停用判定：514 优先；514 明确删除时回落到 513；
      //    任一探测为“未知”则沿用上一次已确定的 tag，不动界面。
      final String? desired;
      if (primary.exists == true) {
        desired = killSwitchVersion;
      } else if (primary.exists == false) {
        if (fallback.exists == true) {
          desired = killSwitchVersionFallback;
        } else if (fallback.exists == false) {
          desired = null; // 两个 tag 都不存在 → 不弹禁用页，正常启动
        } else {
          desired = _lastKillTag; // 513 未知：保留上次已知状态
        }
      } else {
        desired = _lastKillTag; // 514 未知：保留上次已知状态
      }

      _lastKillTag = desired;
      // Flag-1066：红屏停用页可被远程静默下线。
      // 下线时只清本地禁用态，不覆盖滥用保护（与 _clearKillSwitch 同语义）。
      final killEnabled = FeatureGateService.instance.isEnabled(
        FeatureGateService.flag1066KillSwitch,
      );
      if (!killEnabled) {
        _clearKillSwitch();
      } else if (desired == null) {
        _clearKillSwitch();
      } else if (killEnabled &&
          desired == killSwitchVersion &&
          primary.exists == true) {
        _applyKillSwitch(killSwitchVersion, primary);
      } else if (desired == killSwitchVersionFallback &&
          fallback.exists == true) {
        _applyKillSwitch(killSwitchVersionFallback, fallback);
      }
      // desired 非空但本次没拿到该 tag 的 body：上次已渲染的内容保持不变

      // 2) 开发者提醒判定（独立于停用）：禁用态优先，提醒页不覆盖禁用页
      if (disabled.value) return;
      if (developer.exists == true) {
        // Flag-1065：蓝屏开发者提醒可被远程静默下线
        if (!FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1065DeveloperNotice,
        )) {
          return;
        }
        if (_dismissedDeveloperTags.contains(developerNoticeVersion) ||
            UiPrefsService.isPermanentlyDismissed(
              _noticeDismissKey('blue', developerNoticeVersion),
            )) {
          return;
        }
        _applyDeveloperNotice(developerNoticeVersion, developer);
      } else if (developer.exists == false) {
        // tag 已删除：撤下提醒页，并清掉关闭记录（下次若重建则重新提醒）
        _dismissedDeveloperTags.remove(developerNoticeVersion);
        unawaited(
          UiPrefsService.restorePermanentlyDismissed(
            _noticeDismissKey('blue', developerNoticeVersion),
          ),
        );
        final current = releaseNotice.value;
        if (current != null &&
            current.kind == NoticeKind.developerNotice &&
            current.tag == developerNoticeVersion) {
          releaseNotice.value = null;
        }
      }

      // 3) 广播通知（114 号段里除 513/514/515 之外的 tag）：右上角提示卡
      // 旧 114 普通广播可被本地常量或远程标记整体关闭；两者都不影响
      // 上面的 114.515 蓝屏与 114.514/513 红屏探测。
      // Flag-1064：114 号段广播卡可被远程静默下线
      final broadcastEnabled = FeatureGateService.instance.isEnabled(
        FeatureGateService.flag1064Broadcast,
      );
      if (!broadcastEnabled ||
          !enableLegacy114BroadcastNotices ||
          legacyDisable.exists == true) {
        broadcastNotices.value = const [];
      } else {
        await _checkBroadcastCandidates(candidates);
      }
    } catch (e) {
      // 任何异常都不改界面：宁可这次不弹，也不误弹/误清
      _log.warning('Release 提示检查异常（保持原状态）: $e');
    }
  }

  /// 在通知候选项里找最多三条待广播条目，同时展示到右上角。
  Future<void> _checkBroadcastCandidates(
    List<_NoticeCandidate> candidates,
  ) async {
    try {
      final hits = <ReleaseNotice>[];
      for (final raw in candidates) {
        final tag = _normalizeVersion(raw.tag);
        final isBroadcast = isBroadcastTag(tag) || raw.kindHint == 'broadcast';
        if (!isBroadcast) continue;
        // 广播同样必须验签：只有签名能把“拥有私钥”与“能让用户看到这条广播”绑定起来。
        final rawBody = raw.body.trim();
        final verified = await _verifyNotice(tag, rawBody, 'broadcast');
        if (verified == null) {
          _log.warning('广播 $tag 缺少有效签名，跳过');
          continue;
        }
        if (_dismissedBroadcastTags.contains(tag) ||
            UiPrefsService.isPermanentlyDismissed(
              _noticeDismissKey('broadcast', tag),
            )) {
          continue;
        }
        hits.add(
          ReleaseNotice(
            kind: NoticeKind.broadcast,
            title: raw.title,
            body: verified,
            tag: tag,
          ),
        );
        // 列表按发布时间倒序，最多保留三条最新通知。
        if (hits.length == 3) break;
      }

      if (hits.isEmpty) {
        // 号段里没有任何广播条目：撤下卡片，并清掉本次进程的关闭记录
        _dismissedBroadcastTags.clear();
        broadcastNotices.value = const [];
        return;
      }
      if (disabled.value) return;
      broadcastNotices.value = const [];
      for (final notice in hits) {
        final title = notice.title.trim().isEmpty ? '提示' : notice.title.trim();
        final body = notice.body.trim().isEmpty ? '本次通知没有正文内容。' : notice.body.trim();
        final status = await NotificationService().show(
          title,
          body,
          kind: 'schedule',
        );
        if (status == NotificationDeliveryStatus.delivered ||
            status == NotificationDeliveryStatus.disabled ||
            status == NotificationDeliveryStatus.skipped) {
          _dismissedBroadcastTags.add(notice.tag);
          unawaited(
            UiPrefsService.dismissPermanently(
              _noticeDismissKey('broadcast', notice.tag),
            ),
          );
          _log.info('已通过系统通知发送广播 ${notice.tag}: $status');
        } else {
          _log.warning('广播系统通知发送未完成 ${notice.tag}: $status');
        }
      }
    } catch (e) {
      _log.warning('广播通知检查失败（保持原状态）: $e');
    }
  }

  /// 从通知候选项列表中探测固定通知 tag。
  Future<_TagProbe> _probeNoticeCandidate(
    List<_NoticeCandidate> candidates,
    String tag, {
    required String kind,
  }) async {
    try {
      _NoticeCandidate? item;
      for (final candidate in candidates) {
        if (candidate.tag == tag &&
            (candidate.kindHint == null || candidate.kindHint == kind)) {
          item = candidate;
          break;
        }
      }
      if (item == null) return const _TagProbe(exists: false);
      final body = item.body.trim();
      final verified = await _verifyNotice(tag, body, kind);
      if (verified == null) {
        _log.warning('通知 $tag 缺少有效签名，按未生效处理');
        return const _TagProbe(exists: null);
      }
      return _TagProbe(exists: true, title: item.title, body: verified);
    } catch (e) {
      // 超时 / 连接失败 / 5xx：无法判定，绝不当作删除
      _log.warning('通知 $tag 查询失败（保持原状态）: $e');
      return const _TagProbe(exists: null);
    }
  }

  /// 校验一条远程通知的签名，通过则返回去掉签名块后的正文，否则 null。
  ///
  /// 三重绑定：签名块里的 `tag` 必须等于实际 tag、`kind` 必须等于该通道
  /// 的期望值、`sha256` 必须等于去掉签名块后的正文摘要。任何一条不满足
  /// 都视为无效——这样即使有人拿到仓库写权限，也伪造不出一条能弹屏的通知。
  Future<String?> _verifyNotice(String tag, String body, String kind) async {
    if (body.isEmpty) return null;
    final notice = UpdateVerifier.parseNotice(body);
    if (notice == null) return null;
    if (notice.kind != kind) {
      _log.warning('Release $tag 签名块的 kind=${notice.kind}，该通道期望 $kind');
      return null;
    }
    if (notice.tag != tag) {
      _log.warning('Release $tag 签名块声明的 tag=${notice.tag}，与实际不符');
      return null;
    }
    final result = await UpdateVerifier.verifyNotice(notice, body);
    if (!result.ok) {
      _log.warning('Release $tag 通知验签失败：${result.reason}');
      return null;
    }
    return UpdateVerifier.stripNoticeBlocks(body).trim();
  }

  void _applyKillSwitch(String tag, _TagProbe probe) {
    _killSwitchActive = true;
    final current = releaseNotice.value;
    final same =
        current != null &&
        current.kind == NoticeKind.killSwitch &&
        current.tag == tag &&
        current.body == probe.body;
    if (!same) {
      releaseNotice.value = ReleaseNotice(
        kind: NoticeKind.killSwitch,
        tag: tag,
        title: probe.title,
        body: probe.body,
      );
      _log.warning('命中远程停用开关（$tag），应用进入禁用状态');
    }
    if (!disabled.value) disabled.value = true;
  }

  void _clearKillSwitch() {
    final current = releaseNotice.value;
    if (current != null && current.kind == NoticeKind.killSwitch) {
      releaseNotice.value = null;
    }
    if (!_killSwitchActive) return;
    _killSwitchActive = false;
    // 滥用类禁用与停用 tag 无关：tag 被删除时不能顺手把它解除
    if (_abuseTriggered) return;
    disabled.value = false;
    _log.info('停用 tag 均已删除，恢复正常启动');
  }

  void _applyDeveloperNotice(String tag, _TagProbe probe) {
    if (disabled.value) return;
    final current = releaseNotice.value;
    final same =
        current != null &&
        current.kind == NoticeKind.developerNotice &&
        current.tag == tag &&
        current.body == probe.body;
    if (same) return;
    releaseNotice.value = ReleaseNotice(
      kind: NoticeKind.developerNotice,
      tag: tag,
      title: probe.title,
      body: probe.body,
    );
    _log.info('命中开发者提醒 Release（$tag）');
  }

  /// 用系统默认浏览器打开链接
  Future<void> openInBrowser([String? url]) async {
    final target = url ?? repoUrl;
    final ok = await openExternalUrl(target);
    if (!ok) {
      _log.warning('打开链接失败: $target');
    }
  }

  // ---- 应用内直接下载 ----

  /// 按指定平台（默认当前运行平台）从 Release 资源中挑选合适的安装包；找不到返回 null。
  ///
  /// - android → `.apk`
  /// - ios → `.ipa`
  /// - macos → 名称含 "mac" 或 `.dmg` / `.pkg`（优先 `.zip`，因为自动更新靠 ditto 解 zip）
  /// - windows → 名称含 "windows" 或 `.exe` / `.msi`（优先 x64）
  /// - linux → 名称含 "linux" 或 `.appimage` / `.deb` / `.rpm`
  static ReleaseAsset? pickPlatformAssetFor(
    List<ReleaseAsset> assets, {
    String? platform,
  }) {
    if (assets.isEmpty) return null;
    final key = (platform ?? currentPlatformKey).trim().toLowerCase();
    ReleaseAsset? fallback;
    for (final a in assets) {
      final n = a.name.toLowerCase();
      switch (key) {
        case 'android':
          if (n.endsWith('.apk')) return a;
        case 'ios':
          // iOS 自签分发不参与应用内自动更新；仅显式提供 .ipa 时才视为可用。
          if (n.endsWith('.ipa')) return a;
        case 'macos':
          if (n.contains('mac') || n.endsWith('.dmg') || n.endsWith('.pkg')) {
            // 自动更新只接受 zip；dmg/pkg 留作手动安装
            if (n.endsWith('.zip')) return a;
            fallback ??= a;
          }
        case 'windows':
          if (n.contains('windows') ||
              n.endsWith('.exe') ||
              n.endsWith('.msi')) {
            if (n.contains('x64')) return a;
            fallback ??= a;
          }
        case 'linux':
          if (n.contains('linux') ||
              n.endsWith('.appimage') ||
              n.endsWith('.deb') ||
              n.endsWith('.rpm')) {
            return a;
          }
      }
    }
    return fallback;
  }

  /// 按当前平台从 Release 资源中挑选合适的安装包；找不到返回 null。
  ReleaseAsset? pickPlatformAsset(List<ReleaseAsset> assets) =>
      pickPlatformAssetFor(assets);

  /// 用户“下载”文件夹路径
  String _downloadsDir() {
    if (Platform.isIOS) {
      return IosPlatformService.instance.tempDir ?? Directory.systemTemp.path;
    }
    if (Platform.isAndroid) {
      final base = AndroidPlatformService.instance.appDataDir;
      if (base != null && base.isNotEmpty) {
        return '$base/downloads';
      }
      return Directory.systemTemp.path;
    }
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home == null || home.isEmpty) {
      return Directory.systemTemp.path;
    }
    final sep = Platform.pathSeparator;
    return '$home${sep}Downloads';
  }

  /// 直接下载安装包到“下载”文件夹（不跳浏览器）。
  ///
  /// - 独立下载用 Dio 实例：不继承检查更新的 20 秒超时（大文件会超时中断）
  /// - 下载过程中写入 `*.part` 临时文件，成功后原子重命名，避免半截文件
  /// - 目标同名文件已存在时按 `文件名 (2).zip` 顺延，不覆盖旧下载
  /// - 回调 [onProgress] 上报 (已接收字节, 总字节)；总大小未知时 total ≤ 0
  Future<String> downloadRelease(
    ReleaseAsset asset, {
    void Function(int received, int total)? onProgress,
    UpdateDownload? task,
    @visibleForTesting Directory? destinationDirectory,
  }) async {
    final dir = destinationDirectory ?? Directory(_downloadsDir());
    final dirPath = dir.path;
    if (!dir.existsSync()) dir.createSync(recursive: true);

    // 从 URL 推导文件名，异常时用时间戳兜底
    String name;
    try {
      final segments = Uri.parse(asset.url).pathSegments;
      name = segments.isNotEmpty ? segments.last : '';
    } catch (_) {
      name = '';
    }
    if (name.trim().isEmpty || name.contains('/')) {
      final ts = DateTime.now().millisecondsSinceEpoch;
      name = 'GradeMonitor-update-$ts.zip';
    }

    // 同名顺延，避免覆盖
    String targetPath = _join(dirPath, name);
    final job = task ?? UpdateDownload();
    if (job._active || job.cancelled) throw StateError('下载任务不可用');
    job.paused = false;
    if (name == '.' || name == '..' || name.contains('\\'))
      throw FormatException('安装包文件名无效');
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (int i = 2; File(targetPath).existsSync(); i++) {
      targetPath = _join(dirPath, '$stem ($i)$ext');
    }
    // 临时文件：下载完成后改为正式名
    final tmpPath = '$targetPath.part';
    final tmpFile = job._part ?? File(tmpPath);

    // 上次中断留下的 .part 文件可直接续传。大于发布资产标称大小的
    // 临时文件不可能有效，避免 Range 起点落在文件末尾之后。
    var resumeOffset = tmpFile.existsSync() ? tmpFile.lengthSync() : 0;
    if (asset.size > 0 && resumeOffset > asset.size) {
      tmpFile.deleteSync();
      resumeOffset = 0;
    }
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
        headers: {'User-Agent': 'GradeMonitor-UpdateDownload'},
        followRedirects: true,
        validateStatus: (status) => status != null && status < 400,
      ),
    );
    // Dart 桌面端不保证自动继承浏览器的代理路径。显式读取
    // HTTP_PROXY / HTTPS_PROXY / NO_PROXY，使常见的系统代理启动器和
    // 命令行环境与应用内下载保持一致。
    (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
      final client = HttpClient();
      client.findProxy = (uri) => HttpClient.findProxyFromEnvironment(
        uri,
        environment: Platform.environment,
      );
      return client;
    };

    final candidateUrls = <String>[
      asset.url,
      for (final u in asset.fallbackUrls)
        if (u.trim().isNotEmpty && u != asset.url) u,
    ];

    // 大包同时试读两个源的前 128 KiB，直接沿用先读完的连接。
    // 只有胜出的请求可以写文件，另一条连接立即取消。
    Future<void> transfer(List<String> urls, int offset) async {
      final tokens = [for (final _ in urls) CancelToken()];
      job._requests.addAll(tokens);
      final done = Completer<void>();
      int remaining = urls.length;
      int? winner;
      Future<void> attempt(int index) async {
        final token = tokens[index];
        StreamIterator<List<int>>? chunks;
        try {
          final response = await dio.get<ResponseBody>(
            urls[index],
            cancelToken: token,
            options: Options(
              responseType: ResponseType.stream,
              headers: {
                'Accept-Encoding': 'identity',
                if (offset > 0) 'Range': 'bytes=$offset-',
              },
              validateStatus: (code) => code == 200 || code == 206,
            ),
          );
          final partial = response.statusCode == 206;
          final start = partial ? offset : 0;
          final range = response.headers.value('content-range') ?? '';
          if (partial &&
              (!range.startsWith('bytes $offset-') ||
                  (asset.size > 0 &&
                      range !=
                          'bytes $offset-${asset.size - 1}/${asset.size}'))) {
            throw FormatException('续传范围不匹配');
          }
          final length = int.tryParse(
            response.headers.value('content-length') ?? '',
          );
          if (length != null &&
              asset.size > 0 &&
              start + length != asset.size) {
            throw FormatException('更新包大小不匹配');
          }
          final total = asset.size > 0 ? asset.size : (length ?? 0) + start;
          final stream = StreamIterator<List<int>>(response.data!.stream);
          chunks = stream;
          final prefix = <List<int>>[];
          int count = 0;
          do {
            if (!await stream.moveNext()) break;
            prefix.add(stream.current);
            count += stream.current.length;
          } while (urls.length > 1 &&
              count < 128 * 1024 &&
              start + count < total);
          job._check();
          if (count == 0) throw FormatException('空下载响应');
          if (winner != null) return;
          winner = index;
          for (final other in tokens) {
            if (other != token) other.cancel();
          }
          candidateUrls.remove(urls[index]);
          var received = start;
          final output = tmpFile.openWrite(
            mode: partial ? FileMode.append : FileMode.write,
          );
          Stream<List<int>> data() async* {
            yield* Stream.fromIterable(prefix);
            while (await stream.moveNext()) {
              yield stream.current;
            }
          }

          try {
            await output.addStream(
              data().map((bytes) {
                job._check();
                received += bytes.length;
                if (total > 0 && received > total)
                  throw FormatException('更新包超出预期大小');
                onProgress?.call(received, total);
                return bytes;
              }),
            );
          } finally {
            await output.close();
          }
          job._check();
          if (total > 0 && received != total) throw FormatException('下载未完成');
          done.complete();
        } catch (e, st) {
          if (winner == index || (winner == null && remaining == 1)) {
            done.completeError(e, st);
          }
        } finally {
          remaining--;
          job._requests.remove(token);
          token.cancel();
          await chunks?.cancel();
        }
      }

      for (var i = 0; i < urls.length; i++) {
        unawaited(attempt(i));
      }
      await done.future;
    }

    if (!_activeDownloads.add(tmpFile.path)) throw StateError('该安装包正在下载');
    job._part = tmpFile;
    job._active = true;
    try {
      while (asset.size <= 0 || resumeOffset != asset.size) {
        job._check();
        final sources = candidateUrls
            .take(asset.size >= 1024 * 1024 && resumeOffset == 0 ? 2 : 1)
            .toList();
        try {
          await transfer(sources, resumeOffset);
          break;
        } catch (e) {
          job._check();
          if (candidateUrls.contains(sources.first) &&
              sources.every(candidateUrls.contains)) {
            candidateUrls.removeWhere(sources.contains);
          }
          if (candidateUrls.isEmpty) {
            if (resumeOffset > 0 &&
                e is DioException &&
                e.response?.statusCode == 416) {
              candidateUrls.add(sources.first);
              resumeOffset = 0;
              continue;
            }
            rethrow;
          }
          resumeOffset = tmpFile.existsSync() ? tmpFile.lengthSync() : 0;
        }
      }
      final tmp = tmpFile;

      if (!tmp.existsSync()) {
        throw Exception('下载未完成（临时文件丢失）');
      }
      final downloadedSize = tmp.lengthSync();
      if (asset.size > 0 && downloadedSize != asset.size) {
        throw Exception('下载文件大小不符（$downloadedSize / ${asset.size} 字节）');
      }
      // 若远端资产元数据附带 SHA-256 摘要，下载落盘前先做完整性校验，损坏即清理临时文件。
      final expectedDigest = asset.digestHex;
      if (expectedDigest.length == 64) {
        final actualDigest = (await UpdateVerifier.sha256OfFile(
          tmp.path,
        )).toLowerCase();
        if (actualDigest != expectedDigest) {
          try {
            tmp.deleteSync();
          } catch (_) {}
          throw Exception('下载文件 SHA-256 校验失败，已清理损坏文件，请重新下载');
        }
      }
      job._check();
      if (File(targetPath).existsSync()) throw StateError('目标文件已存在');
      tmp.renameSync(targetPath);
      job._part = null;
      onProgress?.call(downloadedSize, downloadedSize);
      _log.info('更新包已下载: $targetPath');
      return targetPath;
    } catch (e) {
      _log.warning('下载更新包失败（已保留断点）: $e');
      rethrow;
    } finally {
      dio.close(force: true);
      _activeDownloads.remove(tmpFile.path);
      job._active = false;
      if (job.cancelled) job._discard();
    }
  }

  final _activeDownloads = <String>{};

  String _join(String dir, String name) => '$dir${Platform.pathSeparator}$name';

  /// 在系统文件管理器中显示已下载的文件 / 文件夹
  Future<void> revealInFileManager(String path) async {
    if (Platform.isIOS) return;
    try {
      if (Platform.isMacOS) {
        await Process.run('open', ['-R', path]);
      } else if (Platform.isWindows) {
        // Windows: 打开所在文件夹（explorer /select 对含空格参数不可靠）
        final dir = Directory(path).existsSync()
            ? path
            : path.substring(0, path.lastIndexOf('\\') + 1);
        await Process.run('explorer', <String>[dir]);
      } else {
        await Process.run('xdg-open', <String>[path]);
      }
    } catch (e) {
      _log.warning('打开文件夹失败: $e');
    }
  }

  /// "v106.0.0.106" / "106.0.0.106-beta" -> "106.0.0.106"
  static String _normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final cut = RegExp(r'[-+]').firstMatch(s);
    if (cut != null) s = s.substring(0, cut.start);
    return s;
  }

  /// 数值逐段比较（缺省段补 0）：latest > current 时返回 true
  static bool _isNewer(String latest, String current) {
    if (current.isEmpty || latest.isEmpty) return false;
    final l = _parseSegments(latest);
    final c = _parseSegments(current);
    final len = l.length > c.length ? l.length : c.length;
    for (int i = 0; i < len; i++) {
      final lv = i < l.length ? l[i] : 0;
      final cv = i < c.length ? c[i] : 0;
      if (lv != cv) return lv > cv;
    }
    return false;
  }

  static List<int> _parseSegments(String version) {
    final s = _normalizeVersion(version);
    return s.split('.').map((p) => int.tryParse(p.trim()) ?? 0).toList();
  }
}

class _NoticeCandidate {
  final String tag;
  final String title;
  final String body;
  final String? kindHint;

  const _NoticeCandidate({
    required this.tag,
    required this.title,
    required this.body,
    this.kindHint,
  });
}

/// 单个 tag 的探测结果
///
/// [exists] 三态：
/// - true  → Release 存在（body 可能为空字符串）
/// - false → 明确的 404，Release 已被删除
/// - null  → 网络/限流/解析异常，**未知**，不得据此改动界面
class _TagProbe {
  final bool? exists;
  final String title;
  final String body;

  const _TagProbe({required this.exists, this.title = '', this.body = ''});
}
