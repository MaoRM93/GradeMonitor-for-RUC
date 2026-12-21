import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../../backend/auth/login_manager.dart';
import '../../core/service/nav_signal.dart';
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../backend/storage/app_prefs_storage.dart';
import '../../backend/storage/cache_storage.dart';
import '../../backend/storage/settings_storage.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../backend/storage/notification_center.dart';
import '../../backend/service/timetable/timetable.dart';
import '../../providers/activities_provider.dart';
import '../../core/network/websocket_service.dart';
import '../../core/utils/meta_separator.dart';
import '../../core/utils/semester_order.dart';
import '../../providers/monitor_provider.dart';
import '../../providers/timetable_provider.dart';
import '../timetable/timetable_section.dart';
import '../scheme/scheme_core.dart';
import '../../providers/grades_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/unified_auth_provider.dart';
import '../../core/service/feature_gate_service.dart';
import '../../widgets/android_keep_alive_guide.dart';
import '../../widgets/collapsing_top_bar.dart';
import '../../widgets/course_guide_dialog.dart';
import '../../widgets/feature_gate.dart';
import '../../widgets/glass_card.dart';
import '../../widgets/toast_host.dart';

// ── 仪表板纵向节奏的标定基准 ──────────────────────────────────────
//
// 以下数值是“1100×720 窗口、100% 缩放”下的设计稿尺寸，**不能**直接当作
// 固定行高使用：整页设计高度约 752px，默认 720px 高时装不下。早期版本把
// 行高写死成设计值，于是第二行统计卡在默认窗口下被底边裁掉。
//
// 注：早期 Windows 端顶部还有 36px 自绘标题栏，内容区只剩 684px；该标题栏
// 已移除（三键改为右上角悬浮胶囊，不再占版面高度），可用高度回到 720px。
//
// 现在这些常量只是 1.0 倍基准，实际尺寸由 [_DashMetrics.of] 按当前可用
// 高度等比收敛；可用高度仍不足时（窗口被拖到最小）由外层滚动兜底。
const double _designStatTopRowHeight = 145;
const double _designStatBottomRowHeight = 112;
const double _designPageTopPad = 44;
const double _designPageBottomPad = 28;
const double _designSectionGap = 18;
const double _designTitleGap = 20;
const double _designMonitorMargin = 20;
const double _designLatestPadV = 24;

/// 整页在 1.0 倍缩放下的标定高度，用于反推缩放系数
const double _designPageHeight = 760;

/// 缩放系数下限：再小就停止压缩、改用滚动，避免文字挤成一团
const double _minLayoutScale = 0.82;

/// 底部统计卡的网格常量。卡间缝隙固定 4px，两行用同一个值，
/// 因此上下两行的左右边界天然对齐（等价于 CSS Grid 的 gap: 4px）。
const double _statGap = 4;
const double _statIconSize = 24;
const double _statLabelSize = 15;

/// 字号自适应下限：再窄也不低于这个值，溢出交给 FittedBox 兜底
const double _statNumberMin = 26;

/// 仪表板按可用高度收敛后的纵向尺寸。
///
/// 只压缩留白与统计卡行高，字号保持不变 —— 缩放文字会破坏视觉层级，
/// 而 10% 幅度内的留白压缩几乎不可察觉。
class _DashMetrics {
  const _DashMetrics({
    required this.scale,
    required this.topPad,
    required this.bottomPad,
    required this.sectionGap,
    required this.titleGap,
    required this.monitorMargin,
    required this.latestPadV,
    required this.statTopRowHeight,
    required this.statBottomRowHeight,
    required this.bodyMaxLines,
  });

  /// 相对设计稿的缩放系数，1.0 表示完全按设计稿排版
  final double scale;
  final double topPad;
  final double bottomPad;
  final double sectionGap;
  final double titleGap;
  final double monitorMargin;
  final double latestPadV;
  final double statTopRowHeight;
  final double statBottomRowHeight;

  /// 最新出分正文行数：高度紧张时从 4 行收到 3 行，
  /// 因为正文是固定字号的整块文本，光压留白腾不出这么多空间
  final int bodyMaxLines;

  /// 按当前可用高度推导实际尺寸。
  factory _DashMetrics.of(double availableHeight) {
    final scale = (availableHeight / _designPageHeight)
        .clamp(_minLayoutScale, 1.0)
        .toDouble();
    return _DashMetrics(
      scale: scale,
      topPad: _designPageTopPad * scale,
      bottomPad: _designPageBottomPad * scale,
      sectionGap: _designSectionGap * scale,
      titleGap: _designTitleGap * scale,
      monitorMargin: _designMonitorMargin * scale,
      latestPadV: _designLatestPadV * scale,
      statTopRowHeight: _designStatTopRowHeight * scale,
      statBottomRowHeight: _designStatBottomRowHeight * scale,
      bodyMaxLines: scale >= 0.95 ? 4 : 3,
    );
  }
}

class DashboardPage extends ConsumerStatefulWidget {
  /// 测试可见：强制经典概览（旧 Bento 回归用），生产为 null。
  @visibleForTesting
  static bool? debugForceClassicOverview;

  const DashboardPage({super.key});
  @override
  ConsumerState<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends ConsumerState<DashboardPage> {
  bool _settingsReady = false;
  String? _lastUsername;
  bool _isQuerying = false;
  bool _isTogglingMonitor = false;

  /// 最近一次成绩/排名变动的通知内容（后端 recent_change.json）
  Map<String, dynamic>? _latestChange;

  /// 通知中心历史（成绩、排名优先，活动择后）。
  List<NotificationCenterEntry> _history = const <NotificationCenterEntry>[];
  int _historyIndex = 0;
  String _eventFilter = 'all';
  StreamSubscription<WsEvent>? _wsSub;

  /// 首页动态卡优先展示的类型：成绩、排名、选课、课表（讲座类通知不覆盖重要事件）。
  static const Set<String> _priorityTypes = {
    'grades',
    'rank',
    'selection',
    'system',
    'timetable',
  };

  @override
  void initState() {
    super.initState();
    FeatureGateService.instance.states.addListener(_onFeatureGatesChanged);
    appPrefsRevisionProvider.addListener(_onFeatureGatesChanged);
    ref.listenManual<AppSettings>(settingsProvider, (previous, next) {
      if (previous?.username != next.username ||
          previous?.workMode != next.workMode ||
          previous?.hasPassword != next.hasPassword) {
        _syncTimetableAccount(next.username);
      }
    });
    Future.microtask(_initLoad);
    final ws = ref.read(webSocketProvider);
    ws.connect();
    _wsSub = ws.eventStream.listen((event) {
      if (!mounted) return;
      if (event.type == WsEventType.gradesChanged ||
          event.type == WsEventType.rankChanged) {
        ref.read(monitorProvider.notifier).fetchStatus();
        ref.read(gradesProvider.notifier).fetchGrades();
        ref.read(rankProvider.notifier).fetchRank();
        _fetchLatestChange();
      } else if (event.type == WsEventType.showNotification) {
        _fetchLatestChange();
      }
    });
  }

  @override
  void dispose() {
    _wsSub?.cancel();
    _wsSub = null;
    FeatureGateService.instance.states.removeListener(_onFeatureGatesChanged);
    appPrefsRevisionProvider.removeListener(_onFeatureGatesChanged);
    super.dispose();
  }

  void _onFeatureGatesChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _initLoad() async {
    // 先加载设置
    await ref.read(settingsProvider.notifier).fetchSettings();
    final settings = ref.read(settingsProvider);
    _lastUsername = settings.username;
    _syncTimetableAccount(settings.username);

    // 加载缓存数据（后端已在内存中持有）
    await _refreshAll();

    // 如果开启了自动监控但未运行，自动启动
    if (!mounted) return;
    final status = ref.read(monitorProvider);
    // 工作模式为“仅查看与管理”或 Flag-1001 停用时不自动拉起监控
    if (settings.workMode != 'view' &&
        featureEnabled(FeatureGateService.flag1001Monitor) &&
        (settings.autoMonitorEnabled || settings.rankMonitorEnabled) &&
        !status.isRunning &&
        settings.username.isNotEmpty) {
      try {
        await ref.read(monitorProvider.notifier).startMonitor();
        ref.read(monitorProvider.notifier).fetchStatus();
      } catch (_) {}
    }

    setState(() => _settingsReady = true);
  }

  Future<void> _refreshAll() async {
    await ref.read(monitorProvider.notifier).fetchStatus();
    await ref.read(gradesProvider.notifier).fetchGrades();
    await ref.read(rankProvider.notifier).fetchRank();
    await _fetchLatestChange();
  }

  /// 读取后端记录的最近一次变动通知（成绩/排名），并同步通知中心历史。
  Future<void> _fetchLatestChange() async {
    try {
      final resp = await ref.read(apiClientProvider).getLatestChange();
      final data = Map<String, dynamic>.from(resp.data as Map);
      final change = data['change'];
      if (!mounted) return;
      setState(() {
        _latestChange = change is Map<String, dynamic> ? change : null;
      });
    } catch (_) {
      // 无记录时静默保持空态
    }
    await _fetchHistory();
  }

  /// 读取本地通知中心历史；成绩、排名、选课、系统优先于讲座。
  Future<void> _fetchHistory() async {
    try {
      final resp = await ref
          .read(apiClientProvider)
          .getNotificationHistory(limit: 60);
      final raw = (resp.data as Map)['events'];
      final list = <NotificationCenterEntry>[];
      if (raw is List) {
        for (final item in raw) {
          final e = NotificationCenterEntry.fromJson(item);
          if (e != null) list.add(e);
        }
      }
      if (!mounted) return;
      final oldPool = _history;
      final oldFiltered = _filterHistory(oldPool);
      final currentId = oldFiltered.isEmpty
          ? null
          : oldFiltered[_historyIndex.clamp(0, oldFiltered.length - 1)].id;
      final newFiltered = _filterHistory(list);
      var newIndex = currentId == null
          ? 0
          : newFiltered.indexWhere((e) => e.id == currentId);
      if (newIndex < 0) newIndex = 0;
      setState(() {
        _history = list;
        _historyIndex = newIndex;
      });
    } catch (_) {
      // 无历史时静默保持空态
    }
  }

  /// 首页历史池：默认把成绩、排名、选课、系统、课表等优先事件排在前面，
  /// 只有不存在优先事件或用户显式选择“讲座”时才展示讲座通知。
  List<NotificationCenterEntry> _filterHistory(
    List<NotificationCenterEntry> pool,
  ) {
    final List<NotificationCenterEntry> filtered;
    if (_eventFilter == 'all') {
      final important = pool
          .where((e) => _priorityTypes.contains(e.type))
          .toList();
      filtered = important.isNotEmpty ? important : pool;
    } else {
      filtered = pool.where((e) => e.type == _eventFilter).toList();
    }
    // 未读优先：同一层次内未读事件排在已读之前，时间仍保持倒序。
    final unread = filtered.where((e) => !e.read).toList();
    final read = filtered.where((e) => e.read).toList();
    return <NotificationCenterEntry>[...unread, ...read];
  }

  /// 手动查询一次。
  ///
  /// 结果反馈统一走 Toast，三态文案固定：
  /// · 有新变化（成绩新增/变动，或排名变动）→“查询成功”
  /// · 查询完成但没有差异 →“查询成功，没有新的变动”
  /// · 请求异常或后端报错 →“查询失败，请稍后再试”
  Future<void> _queryOnce() async {
    if (!FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1002QueryOnce,
    )) {
      return;
    }
    if (_isQuerying) return;
    setState(() => _isQuerying = true);
    final api = ref.read(apiClientProvider);
    try {
      final resp = await api.queryOnce();
      await _refreshAll();
      if (mounted) {
        final results = resp.data is Map ? resp.data['results'] : null;
        final rankError = results is Map ? results['rank_error'] : null;
        final gradesError = results is Map ? results['grades_error'] : null;
        if (gradesError != null && rankError != null) {
          ToastHost().show('查询失败，请稍后再试');
        } else if (rankError != null) {
          ToastHost().show('成绩已更新，排名查询失败，请稍后再试');
        } else if (gradesError != null) {
          ToastHost().show('排名已更新，成绩查询失败，请稍后再试');
        } else {
          ToastHost().show(_hasNewChange(resp.data) ? '查询成功' : '查询成功，没有新的变动');
        }
      }
    } catch (_) {
      if (mounted) ToastHost().show('查询失败，请稍后再试');
    } finally {
      if (mounted) setState(() => _isQuerying = false);
    }
  }

  /// 解析 /api/dev/query-once 的 results，判断本次查询是否真的产生了变化。
  ///
  /// 后端结构：{"results": {"grades": {"new_count", "changed_count"},
  /// "rank": {"changes": [...]}, "grades_error", "rank_error"}}。
  /// 任一侧有新增/变动即视为“有新变化”；解析不出来时按“没有新的变动”处理，
  /// 避免把异常数据说成成功更新。
  bool _hasNewChange(dynamic data) {
    if (data is! Map) return false;
    final results = data['results'];
    if (results is! Map) return false;
    final grades = results['grades'];
    if (grades is Map) {
      final added = grades['new_count'];
      final changed = grades['changed_count'];
      if (added is int && added > 0) return true;
      if (changed is int && changed > 0) return true;
    }
    final rank = results['rank'];
    if (rank is Map) {
      final changes = rank['changes'];
      if (changes is List && changes.isNotEmpty) return true;
    }
    return false;
  }

  /// 启动/停止监控（带 loading 与结果反馈）
  Future<void> _toggleMonitor() async {
    if (_isTogglingMonitor) return;
    setState(() => _isTogglingMonitor = true);
    try {
      final status = ref.read(monitorProvider);
      final s = ref.read(settingsProvider);
      if (status.isRunning) {
        // 停止监控 + 关闭设置中的自动监控开关
        await ref
            .read(settingsProvider.notifier)
            .saveSettings(
              s.copyWith(autoMonitorEnabled: false, rankMonitorEnabled: false),
            );
        await ref.read(monitorProvider.notifier).stopMonitor();
        if (mounted) ToastHost().show('监控已停止');
      } else {
        // 启动监控 + 打开设置中的成绩自动监控开关
        await ref
            .read(settingsProvider.notifier)
            .saveSettings(s.copyWith(autoMonitorEnabled: true));
        await ref.read(monitorProvider.notifier).startMonitor();
        if (mounted) ToastHost().show('监控已启动，将按间隔自动查询');
      }
    } catch (e) {
      if (mounted) ToastHost().show('操作失败: $e');
    } finally {
      await ref.read(monitorProvider.notifier).fetchStatus();
      if (mounted) setState(() => _isTogglingMonitor = false);
    }
  }

  /// 是否使用经典数据概览（五张统计卡）。默认课表；关闭课表或手动选经典时回退。
  bool _useClassicOverview() {
    if (DashboardPage.debugForceClassicOverview != null) {
      return DashboardPage.debugForceClassicOverview!;
    }
    final timetableOn = FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1103Timetable,
    );
    if (!timetableOn) return true;
    // 经典概览已废弃：曾回退的用户强制升级至新版概览。
    if (AppPrefsStorage.readBool(AppPrefsStorage.classicOverview)) {
      AppPrefsStorage.write(AppPrefsStorage.classicOverview, false);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final monitorState = ref.watch(monitorProvider);
    final gradesAsync = ref.watch(gradesProvider);
    final rankAsync = ref.watch(rankProvider);
    final settings = ref.watch(settingsProvider);
    // 活动状态变化（含只读演示回退）时重建，以更新课表叠加层。
    ref.watch(activityControllerProvider);
    final colorScheme = Theme.of(context).colorScheme;

    if (_settingsReady &&
        _lastUsername != null &&
        _lastUsername != settings.username) {
      _lastUsername = settings.username;
      Future.microtask(_refreshAll);
    }

    // “仅查看与管理”模式：仪表板不再展示任何数据卡，只保留一枚“立即查询”
    // 按钮（几何位置与完整模式完全一致），并在屏幕正中给出模式提示。
    final viewOnly = settings.workMode == 'view';
    final classic = _useClassicOverview();
    final showTimetable =
        !viewOnly &&
        !classic &&
        FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1103Timetable,
        );

    return Scaffold(
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final metrics = _DashMetrics.of(constraints.maxHeight);
                final compact = isMobilePlatform || constraints.maxWidth < 600;
                final hPad = compact ? 16.0 : 28.0;
                final topPad = compact ? 24.0 : metrics.topPad;
                final bottomPad = compact ? 16.0 : metrics.bottomPad;

                final bodyChildren = <Widget>[
                  if (!compact) ...[
                    // 桌面端：标题与紧凑成绩监控栏。
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          '首页',
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w500,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        const FeatureGate(
                          flag: FeatureGateService.flag1005DashboardCourseGuide,
                          child: Padding(
                            padding: EdgeInsets.only(left: 12),
                            child: CourseGuideButton(dense: true),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  FeatureGate(
                    flag: FeatureGateService.flag1001Monitor,
                    child: _buildMonitorCard(
                      monitorState,
                      metrics,
                      viewOnly: viewOnly,
                      compact: compact,
                    ),
                  ),
                  if (!viewOnly && monitorState.isRunning)
                    FeatureGate(
                      flag: FeatureGateService.flag1001Monitor,
                      child: const Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(height: 6),
                          AndroidKeepAliveReminderBanner(),
                        ],
                      ),
                    ),
                  if (!viewOnly ||
                      ref.watch(
                        unifiedAuthProvider.select((view) => view.showVExpiry),
                      ))
                    // 第二条：最新动态或微账号失效提示。
                    FeatureGate(
                      flag: FeatureGateService.flag1003LatestCard,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(height: compact ? 8 : 12),
                          _buildLatestCard(
                            gradesAsync,
                            metrics,
                            compact: compact,
                          ),
                        ],
                      ),
                    ),
                  if (!viewOnly) ...[
                    // 第三条：默认课表，经典模式下回退五张统计卡。
                    if (showTimetable)
                      if (compact)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: _buildTimetableArea(compact: true),
                        )
                      else
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 14),
                            child: _buildTimetableArea(compact: false),
                          ),
                        )
                    else
                      FeatureGate(
                        flag: FeatureGateService.flag1004StatTiles,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(height: compact ? 12 : 14),
                            _buildStatTiles(
                              monitorState,
                              rankAsync,
                              metrics,
                              compact: compact,
                            ),
                          ],
                        ),
                      ),
                  ],
                ];

                final padding = EdgeInsets.fromLTRB(
                  hPad,
                  topPad,
                  hPad,
                  bottomPad,
                );

                final Widget content;
                if (compact) {
                  final topInset = MediaQuery.paddingOf(context).top;
                  content = CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverPersistentHeader(
                        pinned: true,
                        delegate: CollapsingTopBarDelegate(
                          title: '首页',
                          topInset: topInset,
                          horizontalPadding: hPad,
                          backgroundColor: Theme.of(
                            context,
                          ).scaffoldBackgroundColor,
                          titleColor: colorScheme.onSurface,
                          expandedHeight: 64,
                          collapsedHeight: 48,
                          expandedFontSize: 26,
                          collapsedFontSize: 18,
                          expandedBottomOffset: 8,
                          titleTrailing: const FeatureGate(
                            flag:
                                FeatureGateService.flag1005DashboardCourseGuide,
                            child: Padding(
                              padding: EdgeInsets.only(left: 12),
                              child: CourseGuideButton(dense: true),
                            ),
                          ),
                        ),
                      ),
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 4, hPad, bottomPad),
                        sliver: SliverList.list(children: bodyChildren),
                      ),
                    ],
                  );
                } else if (showTimetable) {
                  // 桌面端：课表填满剩余高度，不再整页滚动。
                  content = Padding(
                    padding: padding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: bodyChildren,
                    ),
                  );
                } else {
                  content = SingleChildScrollView(
                    padding: padding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: bodyChildren,
                    ),
                  );
                }

                if (isMobilePlatform &&
                    featureEnabled(FeatureGateService.flag1002QueryOnce)) {
                  return RefreshIndicator(
                    onRefresh: _queryOnce,
                    color: colorScheme.primary,
                    child:
                        (content is SingleChildScrollView ||
                            content is CustomScrollView)
                        ? content
                        : SingleChildScrollView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            child: SizedBox(
                              height: constraints.maxHeight,
                              child: content,
                            ),
                          ),
                  );
                }
                return content;
              },
            ),
            if (viewOnly)
              // 居中提示：不拦截点击，保证“立即查询”始终可操作。
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 48,
                          color: colorScheme.primary.withValues(alpha: .45),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '开启完整模式以激活其余功能',
                          style: TextStyle(
                            fontSize: 14,
                            color: colorScheme.onSurface.withValues(alpha: .55),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 仪表板内的课表区域。
  Widget _buildTimetableArea({required bool compact}) {
    final activityOverlays = _activityOverlays();
    return TimetableSection(
      embedded: true,
      plainTable: !compact,
      daily: compact,
      scrollWithParent: compact,
      overlays: activityOverlays,
      onExportIcs: _exportTimetableIcs,
      onToggleFullscreen: () =>
          _openTimetableFullscreen(activityOverlays, compact: compact),
    );
  }

  Future<void> _openTimetableFullscreen(
    List<TimetableOverlayItem> overlays, {
    required bool compact,
  }) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (ctx) {
          final timetable = TimetableSection(
            embedded: false,
            isFullscreen: true,
            daily: compact,
            scrollWithParent: compact,
            overlays: overlays,
            onExportIcs: _exportTimetableIcs,
            onToggleFullscreen: () => Navigator.of(ctx).maybePop(),
          );
          return Scaffold(
            body: SafeArea(
              child: compact
                  ? SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      child: timetable,
                    )
                  : timetable,
            ),
          );
        },
      ),
    );
  }

  /// 将登录账号同步到课表控制器，并注入真实教务数据源；
  /// 注入本身不发起任何请求，只有用户手动刷新才会走真实接口（仅查看模式也允许手动刷新）。
  void _syncTimetableAccount(String username) {
    final controller = ref.read(timetableControllerProvider.notifier);
    controller.switchAccount(username);
    String password = '';
    try {
      final saved = SettingsStorage.loadSettings();
      password = (saved['password'] ?? '').toString();
    } catch (_) {}
    if (TeachingAuth.canQuery(username, password)) {
      controller.configureRepository(
        TimetableRepository.live(account: username, password: password),
      );
    } else {
      controller.configureRepository(null);
    }
  }

  /// ICS 导出：桌面端优先导出到下载/桌面目录并可访问，移动端写入应用文档 exports 目录。
  Future<String?> _exportTimetableIcs(
    TimetableSnapshot snapshot,
    List<CustomScheduleItem> customItems,
  ) async {
    try {
      final String exportDir;
      if (Platform.isAndroid || Platform.isIOS) {
        final docs = await getApplicationDocumentsDirectory();
        exportDir = '${docs.path}/exports';
      } else {
        final downloads = await getDownloadsDirectory();
        exportDir = downloads != null
            ? downloads.path
            : '${CacheStorage.getDataDir()}/exports';
      }
      final state = ref.read(timetableControllerProvider);
      final activityOverlays = _activityOverlays();
      final combinedActivities = <IcsOverlayEvent>[
        for (final o in state.overlays)
          if (!o.isCustom && o.kind == 'activity') o.toIcs(),
        for (final o in activityOverlays) o.toIcs(),
      ];
      final seenUids = <String>{};
      final uniqueActivities = <IcsOverlayEvent>[
        for (final e in combinedActivities)
          if (seenUids.add(e.uid)) e,
      ];
      final path =
          TimetableIcsExporter(
            accountHash: timetableAccountHash(state.account),
          ).exportToDirectory(
            snapshot,
            directory: exportDir,
            semesterId: snapshot.semesterId,
            includeCustom: true,
            includeActivities: true,
            customItems: customItems,
            activities: uniqueActivities,
            now: DateTime.now().toUtc(),
          );
      if (Platform.isMacOS) {
        unawaited(
          Process.run('open', <String>[
            '-R',
            path,
          ]).catchError((_) => ProcessResult(0, 1, '', '')),
        );
      }
      return '已导出至 $path';
    } catch (_) {
      return '导出失败';
    }
  }

  /// 已报名/参与的活动作为课表叠加层（只读，统一换算为北京时间墙上时钟）。
  List<TimetableOverlayItem> _activityOverlays() {
    final empty = <TimetableOverlayItem>[];
    if (!FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1105Activities,
    )) {
      return empty;
    }
    final state = ref.watch(activityControllerProvider);
    final enrolledAids = <String>{for (final item in state.myItems) item.aid};
    final list = <TimetableOverlayItem>[];
    for (final a in state.activities) {
      if (!a.isRegistered && !enrolledAids.contains(a.aid)) continue;
      final start = a.startTime;
      final end = a.endTime;
      if (start == null || end == null) continue;
      list.add(
        TimetableOverlayItem(
          id: 'activity-${a.aid}',
          title: a.name,
          start: beijingWallClock(start),
          end: beijingWallClock(end),
          location: a.location,
          note: a.category,
          kind: 'activity',
        ),
      );
    }
    return list;
  }

  /// 成绩监控栏：标题、状态、最近成功查询时间、立即查询及启动/停止。
  ///
  /// 主按钮明确作用于成绩监控；其他后台任务在“监控详情”分项菜单中管理。
  Widget _buildMonitorCard(
    MonitorStatus status,
    _DashMetrics metrics, {
    bool viewOnly = false,
    bool compact = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final running = status.isRunning;
    final statusColor = running
        ? AppTheme.success
        : colorScheme.onSurface.withValues(alpha: .55);

    return Container(
      margin: EdgeInsets.only(top: compact ? 0 : 4, bottom: compact ? 2 : 6),
      padding: EdgeInsets.symmetric(horizontal: 0, vertical: compact ? 8 : 9),
      child: compact
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (!viewOnly) ...[
                  PulsingStatusDot(active: running),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      running ? '成绩监控运行中' : '成绩监控已停止',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: statusColor,
                      ),
                    ),
                  ),
                ] else
                  Expanded(
                    child: Text(
                      '成绩查询',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: colorScheme.onSurface,
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                FeatureGate(
                  flag: FeatureGateService.flag1002QueryOnce,
                  child: _MonitorIconButton(
                    icon: Icons.search_rounded,
                    tooltip: _isQuerying ? '查询中…' : '立即查询',
                    color: colorScheme.primary,
                    loading: _isQuerying,
                    onTap: _isQuerying ? null : _queryOnce,
                  ),
                ),
                if (!viewOnly) ...[
                  const SizedBox(width: 8),
                  _MonitorIconButton(
                    icon: running
                        ? Icons.stop_rounded
                        : Icons.play_arrow_rounded,
                    tooltip: running ? '停止成绩监控' : '启动成绩监控',
                    color: running ? AppTheme.error : AppTheme.success,
                    loading: _isTogglingMonitor,
                    onTap: _isTogglingMonitor ? null : _toggleMonitor,
                  ),
                ],
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (!viewOnly) PulsingStatusDot(active: running),
                      Text(
                        viewOnly ? '成绩查询' : (running ? '成绩监控运行中' : '成绩监控已停止'),
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w500,
                          color: viewOnly ? colorScheme.onSurface : statusColor,
                        ),
                      ),
                      if (!viewOnly) _QueryCountBadge(status: status),
                    ],
                  ),
                ),
                FeatureGate(
                  flag: FeatureGateService.flag1002QueryOnce,
                  child: _ControlButton(
                    icon: _isQuerying ? null : Icons.search_rounded,
                    label: _isQuerying ? '查询中，请稍候' : '立即查询',
                    color: colorScheme.primary,
                    loading: _isQuerying,
                    onTap: _isQuerying ? null : _queryOnce,
                  ),
                ),
                if (!viewOnly) ...[
                  const SizedBox(width: 8),
                  _ControlButton(
                    icon: running
                        ? Icons.stop_rounded
                        : Icons.play_arrow_rounded,
                    label: running ? '停止成绩监控' : '启动成绩监控',
                    color: running ? AppTheme.error : AppTheme.success,
                    loading: _isTogglingMonitor,
                    onTap: _isTogglingMonitor ? null : _toggleMonitor,
                  ),
                ],
              ],
            ),
    );
  }

  /// “最新动态”卡：事件类型、时间、核心结果与详情入口。
  ///
  /// - 固定高度（桌面 100，介于 88–112），后台刷新不会跳动；
  /// - 默认定位到最新一条成绩/排名/选课/课表事件，讲座不覆盖重要事件；
  /// - 手动左右切换历史与事件类型，不自动轮播；无动态时收成一行。
  Widget _buildLatestCard(
    AsyncValue<List<GradeCourse>> gradesAsync,
    _DashMetrics metrics, {
    bool compact = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final settings = ref.read(settingsProvider);
    final tinyColor = cs.onSurface.withValues(alpha: .42);

    if (ref.watch(unifiedAuthProvider.select((view) => view.showVExpiry))) {
      return GlassCard(
        borderRadius: embeddedTimetableCardRadius,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 16 : 22,
          vertical: 14,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '您的微账号登录似乎已经失效',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              '这可能会影响您使用职业讲座相关功能。请您在校园网下前往设置-账号与登录重新登录。',
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    final pool = _historyPool();
    final filtered = _filterHistory(pool);
    final hasEvents = filtered.isNotEmpty;
    final index = filtered.isEmpty
        ? 0
        : _historyIndex.clamp(0, filtered.length - 1);

    if (!hasEvents) {
      final grades = gradesAsync.asData?.value;
      final latest = _latestCourse(grades);
      final hint = settings.username.isEmpty
          ? '暂无动态'
          : latest == null
          ? '暂无动态'
          : '最新课程  ${latest.kcname}';
      return GlassCard(
        borderRadius: embeddedTimetableCardRadius,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 16 : 22,
          vertical: 12,
        ),
        child: SizedBox(
          height: 24,
          child: Row(
            children: [
              _TagChip('暂无更新', cs.onSurface.withValues(alpha: .42)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: cs.onSurface.withValues(alpha: .55),
                  ),
                ),
              ),
              if (pool.isNotEmpty) _historyTypeMenu(cs, pool, tinyColor),
            ],
          ),
        ),
      );
    }

    final entry = filtered[index];
    final payload = entry.payload;
    final entries = _parseEntries(payload, gradesAsync.asData?.value);
    var subtitle = entry.title;
    var body = entry.message.replaceAll('\n', metaSeparator);

    if (entries.isNotEmpty) {
      final rawCount = payload['courseCount'];
      var n = rawCount is int && rawCount > 0 ? rawCount : entries.length;
      if (n > entries.length && entries.length < 3) n = entries.length;
      if (n == 1) {
        subtitle = entries.first.name;
        body = _entryLine(entries.first, withName: false);
      } else if (n == 2) {
        subtitle = '${entries.first.name} 等 2 门';
        body =
            '${_entryLine(entries[0], withName: true)}${metaSeparator}${_entryLine(entries[1], withName: true)}';
      } else {
        subtitle = '$n 门课程有更新';
        body = '多门成绩更新，请前往“成绩单”页面查看具体情况';
      }
    } else if (entry.type == 'rank') {
      final idx = subtitle.indexOf('：');
      if (idx >= 0) subtitle = subtitle.substring(idx + 1);
    }
    if (subtitle.trim().isEmpty) subtitle = '成绩与排名更新';
    if (body.trim().isEmpty) body = '详情见“成绩单”';

    final normalizedType = entry.type.startsWith('timetable')
        ? 'timetable'
        : entry.type;
    final timeLabel = _formatEventTime(entry.at);
    final detailLabel = switch (normalizedType) {
      'activity' || 'activities' => '查看活动',
      'timetable' => '查看课表',
      _ => '查看完整成绩',
    };
    final canDetail = FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1003LatestCard,
    );
    void openDetail() {
      if (entry.id.isNotEmpty && entry.id != 'legacy-change' && !entry.read) {
        unawaited(
          ref
              .read(apiClientProvider)
              .markNotificationsRead(ids: [entry.id])
              .then<void>((_) {}, onError: (_) {}),
        );
      }
      if (normalizedType == 'activity' || normalizedType == 'activities') {
        requestNav(AppNavTarget.activities);
      } else if (normalizedType == 'timetable') {
        if (FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1118MonitorDevNotice,
        )) {
          ToastHost().show('紧锣密鼓开发中，敬请期待！');
        }
        unawaited(ref.read(timetableControllerProvider.notifier).refresh());
      } else {
        requestNav(AppNavTarget.grades);
      }
    }

    return GlassCard(
      borderRadius: embeddedTimetableCardRadius,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 16 : 22,
        vertical: compact ? 10 : 12,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(embeddedTimetableCardRadius),
        onTap: canDetail ? openDetail : null,
        child: SizedBox(
          height: compact ? 96 : 100,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                height: 26,
                child: Row(
                  children: [
                    _historyTypeMenu(
                      cs,
                      pool,
                      tinyColor,
                      current: normalizedType,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        timeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: tinyColor),
                      ),
                    ),
                    if (filtered.length > 1) ...[
                      _IconTap(
                        icon: Icons.chevron_left_rounded,
                        tooltip: '上一条',
                        color: cs.onSurface.withValues(alpha: .6),
                        onTap: () => setState(() {
                          _historyIndex =
                              (index - 1 + filtered.length) % filtered.length;
                        }),
                      ),
                      Text(
                        '${index + 1}/${filtered.length}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: tinyColor,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      _IconTap(
                        icon: Icons.chevron_right_rounded,
                        tooltip: '下一条',
                        color: cs.onSurface.withValues(alpha: .6),
                        onTap: () => setState(() {
                          _historyIndex = (index + 1) % filtered.length;
                        }),
                      ),
                      const SizedBox(width: 4),
                    ],
                    if (canDetail && !compact)
                      _TextTap(
                        label: '$detailLabel →',
                        color: cs.primary,
                        tooltip: detailLabel,
                        onTap: openDetail,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 17 : 18,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                body,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 13 : 13.5,
                  color: cs.onSurface.withValues(alpha: .78),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 手动切换历史/事件类型后的动态池：优先展示未读的重要事件。
  List<NotificationCenterEntry> _historyPool() {
    if (_history.isNotEmpty) return _history;
    final legacy = _latestChange;
    if (legacy != null) {
      final title = (legacy['title'] ?? legacy['type'] ?? '最新动态').toString();
      final message = (legacy['message'] ?? legacy['body'] ?? '').toString();
      final type = (legacy['type'] ?? 'grades').toString();
      final atRaw =
          (legacy['at'] ?? legacy['time'] ?? legacy['timestamp'] ?? '')
              .toString();
      final at = atRaw.isEmpty ? DateTime.now().toIso8601String() : atRaw;
      return <NotificationCenterEntry>[
        NotificationCenterEntry(
          id: 'legacy-change',
          type: type == 'rank' ? 'rank' : 'grades',
          title: title,
          message: message,
          at: at,
          payload: Map<String, dynamic>.from(legacy),
          read: false,
        ),
      ];
    }
    return const <NotificationCenterEntry>[];
  }

  String _eventLabel(String type) {
    if (type.startsWith('timetable')) return '课表';
    return switch (type) {
      'grades' => '成绩',
      'rank' => '排名',
      'activity' || 'activities' => '讲座',
      'timetable' => '课表',
      'selection' => '选课',
      'system' => '系统',
      _ => '动态',
    };
  }

  Color _eventColor(String type, ColorScheme cs) {
    if (type.startsWith('timetable')) return const Color(0xFF7C3AED);
    return switch (type) {
      'grades' => cs.primary,
      'rank' => AppTheme.success,
      'activity' || 'activities' => const Color(0xFFD97706),
      'timetable' => const Color(0xFF7C3AED),
      'selection' => const Color(0xFF0891B2),
      'system' => cs.onSurface.withValues(alpha: .65),
      _ => cs.primary,
    };
  }

  String _formatEventTime(String rawAt) {
    final parsed = DateTime.tryParse(rawAt);
    if (parsed == null) return '';
    final local = parsed.toLocal();
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final hm = '${two(local.hour)}:${two(local.minute)}';
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return '今天 $hm';
    }
    return '${two(local.month)}-${two(local.day)} $hm';
  }

  /// 事件类型标签：点击后手动切换查看的事件类型。
  Widget _historyTypeMenu(
    ColorScheme cs,
    List<NotificationCenterEntry> pool,
    Color tinyColor, {
    String? current,
  }) {
    final types = <String>[];
    for (final e in pool) {
      if (!types.contains(e.type)) types.add(e.type);
    }
    final currentFilter = _eventFilter == 'all' || !types.contains(_eventFilter)
        ? 'all'
        : _eventFilter;
    final label = currentFilter == 'all'
        ? (current == null ? _eventLabel('grades') : _eventLabel(current))
        : _eventLabel(currentFilter);
    final color = currentFilter == 'all'
        ? (current == null ? cs.primary : _eventColor(current, cs))
        : _eventColor(currentFilter, cs);
    return PopupMenuButton<String>(
      tooltip: '切换事件类型',
      clipBehavior: Clip.antiAlias,
      borderRadius: AppShape.inner,
      initialValue: currentFilter,
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      onSelected: (v) => setState(() {
        _eventFilter = v;
        _historyIndex = 0;
      }),
      itemBuilder: (context) => [
        const PopupMenuItem<String>(value: 'all', child: Text('全部')),
        for (final t in types)
          PopupMenuItem<String>(value: t, child: Text(_eventLabel(t))),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .12),
          borderRadius: AppShape.inner,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down_rounded, size: 16, color: color),
          ],
        ),
      ),
    );
  }

  /// 单门成绩正文：绩点 / 平时成绩 / 期末成绩 / 加权成绩
  String _entryLine(_LatestEntry e, {required bool withName}) {
    final prefix = withName ? '${e.name}： ' : '';
    return '$prefix${joinMeta(['绩点：${e.gpa}', '平时成绩：${_dashIfEmpty(e.daily)}', '期末成绩：${_dashIfEmpty(e.finalScore)}', '加权成绩：${_dashIfEmpty(e.weighted)}'])}';
  }

  String _dashIfEmpty(String v) => v.trim().isEmpty ? '-' : v.trim();

  /// 平均学分绩点（Σ学分绩点 ÷ Σ学分，单课即 jd/xf），最高 4.0；PF 制显示 P / F
  String _avgGpaOf(GradeCourse c) {
    final pf = CoreGpaUtil.passFailDisplayLabel(c);
    if (pf != null) return pf;
    final xf = double.tryParse(c.xf) ?? 0;
    final jd = double.tryParse(c.jd) ?? 0;
    if (xf <= 0) return '0.0';
    return (jd / xf).toStringAsFixed(1);
  }

  /// 解析后端结构化 courses；缺失时回退到本地最新一门成绩
  List<_LatestEntry> _parseEntries(
    Map<String, dynamic>? change,
    List<GradeCourse>? grades,
  ) {
    final raw = change?['courses'];
    final list = <_LatestEntry>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        final name = (m['name'] ?? '').toString().trim();
        if (name.isEmpty) continue;
        list.add(
          _LatestEntry(
            name: name,
            gpa: _dashIfEmpty((m['gpa'] ?? '').toString()),
            daily: (m['daily'] ?? '').toString(),
            finalScore: (m['final'] ?? '').toString(),
            weighted: (m['weighted'] ?? '').toString(),
          ),
        );
      }
    }
    if (list.isNotEmpty) return list;

    // 后端旧格式（无 courses）：若标题里带课程名且本地有对应课程则补齐字段
    if (change != null) return const [];

    final latest = _latestCourse(grades);
    if (latest == null) return const [];
    return [
      _LatestEntry(
        name: latest.kcname,
        gpa: _avgGpaOf(latest),
        daily: latest.cjxm1,
        finalScore: latest.cjxm3,
        weighted: latest.zcj,
      ),
    ];
  }

  /// 取最新一门成绩：最新学期（xnxq 降序）中后端列表的最后一门
  GradeCourse? _latestCourse(List<GradeCourse>? grades) {
    if (grades == null || grades.isEmpty) return null;
    final settings = ref.read(settingsProvider);
    final list = settings.hideUnknownCourses
        ? grades.where((g) => g.kcname != '未知课程').toList()
        : grades.toList();
    if (list.isEmpty) return null;

    final latestSem = list
        .map((g) => g.xnxq)
        .reduce((a, b) => SemesterOrder.compareDesc(a, b) <= 0 ? a : b);
    GradeCourse? result;
    for (final g in list) {
      if (g.xnxq == latestSem) result = g;
    }
    return result;
  }

  /// 底部统计卡：Bento Grid（上三下二），五张卡共用同一个背景 Token。
  ///
  /// 视觉上拼成一个完整的大圆角矩形：只有组合最外侧四角是
  /// [AppShape.cornerHero]，其余一律 [AppShape.cornerSmall]，
  /// 卡与卡之间留 4px 缝隙露出页面底色。
  /// 顺序：GPA → 班级排名 → 专业排名 → 修读课程 → 查询次数
  Widget _buildStatTiles(
    MonitorStatus status,
    AsyncValue<RankData?> rankAsync,
    _DashMetrics metrics, {
    bool compact = false,
  }) {
    final rd = rankAsync.asData?.value;

    final gpaTile = _StatTileData(
      icon: Icons.school_rounded,
      iconColor: const Color(0xFF8B5CF6),
      label: 'GPA',
      value: rd?.pjxfjd ?? 'N/A',
      numberSize: compact ? 50 : 76,
      decimalSmall: true,
    );
    final classRankTile = _StatTileData(
      icon: Icons.groups_rounded,
      iconColor: const Color(0xFFF59E0B),
      label: '班级排名',
      value: rd?.bjpm ?? 'N/A',
      numberSize: compact ? 42 : 64,
    );
    final majorRankTile = _StatTileData(
      icon: Icons.emoji_events_rounded,
      iconColor: const Color(0xFF6366F1),
      label: '专业排名',
      value: rd?.pm ?? 'N/A',
      numberSize: compact ? 42 : 64,
    );
    final courseCountTile = _StatTileData(
      icon: Icons.menu_book_rounded,
      iconColor: const Color(0xFF10B981),
      label: '修读课程',
      value: rd?.countnum ?? 'N/A',
      numberSize: compact ? 40 : 60,
    );
    final queryCountTile = _StatTileData(
      icon: Icons.query_stats_rounded,
      iconColor: const Color(0xFF3B82F6),
      label: '查询次数',
      value: '${status.totalQueries}',
      numberSize: compact ? 40 : 60,
    );

    final bottomRow = <_StatTileData>[
      courseCountTile,
      if (featureEnabled(FeatureGateService.flag1073QueryCount)) queryCountTile,
    ];

    if (compact) {
      // 移动端 1-2-2 Bento Grid：严格保持“仅最外侧四角为 cornerHero (32px)，
      // 其余全部 cornerSmall (8px)，缝隙 4px”的组合形状规范；适当增加行高与
      // 顶部间距，让标题避开状态栏并使整组卡片自然填满首页视野。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 94,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _statRow(
                [gpaTile],
                isTopRow: true,
                isBottomRow: false,
                vertical: false,
                compact: true,
              ),
            ),
          ),
          const SizedBox(height: _statGap),
          SizedBox(
            height: 108,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _statRow(
                [classRankTile, majorRankTile],
                isTopRow: false,
                isBottomRow: false,
                vertical: true,
                compact: true,
              ),
            ),
          ),
          const SizedBox(height: _statGap),
          SizedBox(
            height: 108,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _statRow(
                bottomRow,
                isTopRow: false,
                isBottomRow: true,
                vertical: true,
                compact: true,
              ),
            ),
          ),
        ],
      );
    }

    final topRow = <_StatTileData>[gpaTile, classRankTile, majorRankTile];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: metrics.statTopRowHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _statRow(
              topRow,
              isTopRow: true,
              isBottomRow: false,
              vertical: true,
            ),
          ),
        ),
        const SizedBox(height: _statGap),
        SizedBox(
          height: metrics.statBottomRowHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _statRow(
              bottomRow,
              isTopRow: false,
              isBottomRow: true,
              vertical: false,
            ),
          ),
        ),
      ],
    );
  }

  /// 一行卡片的子节点：`Expanded` 等分即 CSS Grid 的 `repeat(n, 1fr)`。
  /// 缝隙是固定 4px 的 SizedBox，所以上下两行的左右边界必然对齐。
  List<Widget> _statRow(
    List<_StatTileData> items, {
    required bool isTopRow,
    required bool isBottomRow,
    required bool vertical,
    bool compact = false,
  }) {
    final row = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      if (i > 0) row.add(const SizedBox(width: _statGap));
      row.add(
        Expanded(
          child: _StatCard(
            radius: _statCornerRadius(
              isTopRow: isTopRow,
              isBottomRow: isBottomRow,
              isFirst: i == 0,
              isLast: i == items.length - 1,
            ),
            child: vertical
                ? _statTileVertical(items[i], compact: compact)
                : _statTileHorizontal(items[i], compact: compact),
          ),
        ),
      );
    }
    return row;
  }

  /// 组合式圆角：只有整个组合最外侧的四个角用大圆角，其余全是小圆角。
  /// 规则统一收在 [AppShape.gridCell]，与全程序其余容器保持一致。
  BorderRadius _statCornerRadius({
    required bool isTopRow,
    required bool isBottomRow,
    required bool isFirst,
    required bool isLast,
  }) => AppShape.gridCell(
    topRow: isTopRow,
    bottomRow: isBottomRow,
    first: isFirst,
    last: isLast,
  );

  /// 数字字号随卡片可用宽度收缩，但不超过设计稿字号，也不低于 [min]。
  double _statNumberSize(double available, double design, double factor) =>
      (available * factor).clamp(_statNumberMin, design).toDouble();

  /// 第一行：顶部图标+指标名，超大数字沉到底部。
  ///
  /// 数字用 Spacer 顶到卡片底边而不是居中，是为了让 GPA(104) 与两个排名(88)
  /// 三个不同字号的数字共享同一条基线 —— 标题基线与内边距也因此完全一致。
  Widget _statTileVertical(_StatTileData tile, {bool compact = false}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(16, 13, 16, 13)
          : const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = _statNumberSize(
            constraints.maxWidth,
            tile.numberSize,
            .45,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _statHeader(tile, cs, compact: compact),
              const Spacer(),
              _statNumber(
                tile.value,
                size,
                cs,
                decimalSmall: tile.decimalSmall,
              ),
            ],
          );
        },
      ),
    );
  }

  /// 第二行：左侧图标+指标名，右侧超大数字，左右垂直居中、数字靠右。
  Widget _statTileHorizontal(_StatTileData tile, {bool compact = false}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(16, 12, 18, 12)
          : const EdgeInsets.fromLTRB(16, 12, 20, 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = _statNumberSize(
            constraints.maxWidth,
            tile.numberSize,
            .23,
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 左侧留 6 份，保证“修读课程”这类四字标签在最小窗口下不被截断
              Expanded(flex: 6, child: _statHeader(tile, cs, compact: compact)),
              const SizedBox(width: 16),
              Expanded(
                flex: 5,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _statNumber(
                    tile.value,
                    size,
                    cs,
                    decimalSmall: tile.decimalSmall,
                    alignRight: true,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 图标 + 指标名（同一行，两行卡片共用，保证基线与内边距一致）
  Widget _statHeader(
    _StatTileData tile,
    ColorScheme cs, {
    bool compact = false,
  }) {
    return Row(
      children: [
        Icon(
          tile.icon,
          size: compact ? 20 : _statIconSize,
          color: tile.iconColor,
        ),
        SizedBox(width: compact ? 8 : 10),
        Expanded(
          child: Text(
            tile.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 13.5 : _statLabelSize,
              fontWeight: FontWeight.w500,
              height: 1.1,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  /// 超大统计数字。Regular 字重 + 等宽数字，小数点与多位数按比例缩小。
  Widget _statNumber(
    String value,
    double size,
    ColorScheme cs, {
    bool decimalSmall = false,
    bool alignRight = false,
  }) {
    final base = TextStyle(
      fontSize: size,
      fontWeight: FontWeight.w400,
      height: 1.0,
      letterSpacing: size * -.015,
      color: cs.onSurface,
      // tabular-nums：位数变化时数字宽度不跳动，视觉中心保持稳定
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final dot = decimalSmall ? value.indexOf('.') : -1;

    final Widget text;
    if (dot >= 0) {
      // GPA：整数部分满字号，小数部分缩到一半，两者共享同一条基线
      text = Text.rich(
        TextSpan(
          style: base,
          children: [
            TextSpan(text: value.substring(0, dot)),
            TextSpan(
              text: value.substring(dot),
              style: TextStyle(fontSize: size * .5),
            ),
          ],
        ),
        maxLines: 1,
      );
    } else {
      // 整串数字同一字号：位数变化只影响总宽，不产生大小混排，
      // 数字的视觉重心因此始终落在卡片内的同一位置
      text = Text(value, maxLines: 1, style: base);
    }

    // 兜底：窗口被拖到极窄时等比缩小，绝不允许裁切或溢出
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: alignRight ? Alignment.centerRight : Alignment.centerLeft,
      child: text,
    );
  }
}

/// 底部统计卡的一张卡：统一的容器底色 + 由位置推导的组合式圆角。
class _StatCard extends StatelessWidget {
  const _StatCard({required this.radius, required this.child});
  final BorderRadius radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      // 五张卡共用同一个主题 Token（与重构前的统计卡一致）
      color: Theme.of(context).backgrounds.surfaceElevated,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// 底部统计卡的展示数据
class _StatTileData {
  const _StatTileData({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    required this.numberSize,
    this.decimalSmall = false,
  });
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;

  /// 设计稿字号上限，实际渲染值按卡片宽度收缩
  final double numberSize;
  final bool decimalSmall;
}

class _TagChip extends StatelessWidget {
  final String text;
  final Color color;
  const _TagChip(this.text, this.color);
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .12),
      borderRadius: AppShape.inner,
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: color),
    ),
  );
}

class _MonitorIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback? onTap;
  final bool loading;
  const _MonitorIconButton({
    required this.icon,
    required this.tooltip,
    required this.color,
    this.onTap,
    this.loading = false,
  });
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = Color.alphaBlend(
      color.withValues(alpha: .14),
      AppShape.groupFill(scheme),
    );
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: bg,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 36,
              height: 36,
              child: Center(
                child: loading
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: color,
                        ),
                      )
                    : Icon(icon, size: 19, color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  final bool loading;
  const _ControlButton({
    this.icon,
    required this.label,
    required this.color,
    this.onTap,
    this.loading = false,
  });
  @override
  Widget build(BuildContext c) => Material(
    color: color.withValues(alpha: .1),
    borderRadius: AppShape.inner,
    child: InkWell(
      onTap: onTap,
      borderRadius: AppShape.inner,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (loading) ...[
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.blueAccent,
                ),
              ),
              const SizedBox(width: 8),
            ] else if (icon != null) ...[
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 最新出分卡的一门课程数据
class _LatestEntry {
  final String name;
  final String gpa;
  final String daily;
  final String finalScore;
  final String weighted;
  const _LatestEntry({
    required this.name,
    required this.gpa,
    required this.daily,
    required this.finalScore,
    required this.weighted,
  });
}

/// 最近成功查询时间：当日显示 HH:mm，跨日显示 MM-dd HH:mm。
String timeLabelOf(String raw) {
  final dt = DateTime.tryParse(raw);
  if (dt == null) return raw;
  final local = dt.toLocal();
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final hm = '${two(local.hour)}:${two(local.minute)}';
  if (local.year == now.year &&
      local.month == now.month &&
      local.day == now.day) {
    return hm;
  }
  return '${two(local.month)}-${two(local.day)} $hm';
}

/// 查询次数只读胶囊：展示累计查询次数，不提供点击交互。
class _QueryCountBadge extends StatelessWidget {
  const _QueryCountBadge({required this.status});
  final MonitorStatus status;

  @override
  Widget build(BuildContext context) {
    final showCount = FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1073QueryCount,
    );
    if (!showCount) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(left: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '查询 ${status.totalQueries} 次',
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          color: cs.primary,
        ),
      ),
    );
  }
}

/// 无背景的图标点击（Tooltip 必备，供历史手动切换使用）。
class _IconTap extends StatelessWidget {
  const _IconTap({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: InkResponse(
      onTap: onTap,
      radius: 18,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(icon, size: 20, color: color, semanticLabel: tooltip),
      ),
    ),
  );
}

/// 无背景的文本点击（Tooltip 必备，供“查看完整成绩/查看活动”使用）。
class _TextTap extends StatelessWidget {
  const _TextTap({
    required this.label,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });
  final String label;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: InkResponse(
      onTap: onTap,
      radius: 18,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
      ),
    ),
  );
}
