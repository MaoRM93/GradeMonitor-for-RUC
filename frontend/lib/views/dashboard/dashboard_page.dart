import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/service/nav_signal.dart';
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../core/network/websocket_service.dart';
import '../../providers/monitor_provider.dart';
import '../../providers/grades_provider.dart';
import '../../providers/settings_provider.dart';
import '../../core/service/feature_gate_service.dart';
import '../../widgets/android_keep_alive_guide.dart';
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

  @override
  void initState() {
    super.initState();
    FeatureGateService.instance.states.addListener(_onFeatureGatesChanged);
    Future.microtask(_initLoad);
    final ws = ref.read(webSocketProvider);
    ws.connect();
    ws.eventStream.listen((event) {
      if (event.type == WsEventType.gradesChanged ||
          event.type == WsEventType.rankChanged) {
        ref.read(monitorProvider.notifier).fetchStatus();
        ref.read(gradesProvider.notifier).fetchGrades();
        ref.read(rankProvider.notifier).fetchRank();
        _fetchLatestChange();
      }
    });
  }

  @override
  void dispose() {
    FeatureGateService.instance.states.removeListener(_onFeatureGatesChanged);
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

  /// 读取后端记录的最近一次变动通知（成绩/排名）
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
        ToastHost().show(
          _hasNewChange(resp.data) ? '查询成功' : '查询成功，没有新的变动',
        );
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

  @override
  Widget build(BuildContext context) {
    final monitorState = ref.watch(monitorProvider);
    final gradesAsync = ref.watch(gradesProvider);
    final rankAsync = ref.watch(rankProvider);
    final settings = ref.watch(settingsProvider);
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

    return Scaffold(
      body: SafeArea(
        // 整页高度必须显式交给 LayoutBuilder 计算：仪表板设计稿高约 752px，
        // 1100×720 默认窗口下本来就装不下，早期版本因此把第二行统计卡裁在
        // 了窗口底边。顶部 36px 自绘标题栏移除后可用高度回到 720px，
        // 但仍不足以 1:1 排下设计稿，等比收敛逻辑必须保留。
        child: Stack(
          fit: StackFit.expand,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final metrics = _DashMetrics.of(constraints.maxHeight);
                final compact = constraints.maxWidth < 600;
                final hPad = compact ? 16.0 : 28.0;
                final topPad = compact ? 30.0 : metrics.topPad;
                final bottomPad = compact ? 16.0 : metrics.bottomPad;
                final scroll = SingleChildScrollView(
                  physics: compact
                      ? const AlwaysScrollableScrollPhysics()
                      : null,
                  padding: EdgeInsets.fromLTRB(hPad, topPad, hPad, bottomPad),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Text(
                            '仪表板',
                            style: TextStyle(
                              fontSize: compact ? 26 : 28,
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          const FeatureGate(
                            flag:
                                FeatureGateService.flag1005DashboardCourseGuide,
                            child: Padding(
                              padding: EdgeInsets.only(left: 12),
                              child: CourseGuideButton(dense: true),
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: compact ? 12 : metrics.titleGap),
                      // 监控行始终保留：即使只看不推，用户也需要一枚手动查询入口。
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
                              SizedBox(height: 8),
                              AndroidKeepAliveReminderBanner(),
                            ],
                          ),
                        ),
                      if (!viewOnly) ...[
                        FeatureGate(
                          flag: FeatureGateService.flag1003LatestCard,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(
                                height: compact ? 14 : metrics.sectionGap,
                              ),
                              _buildLatestCard(
                                gradesAsync,
                                metrics,
                                compact: compact,
                              ),
                            ],
                          ),
                        ),
                        FeatureGate(
                          flag: FeatureGateService.flag1004StatTiles,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(
                                height: compact ? 14 : metrics.sectionGap,
                              ),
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
                    ],
                  ),
                );
                if (isMobilePlatform &&
                    featureEnabled(FeatureGateService.flag1002QueryOnce)) {
                  return RefreshIndicator(
                    onRefresh: _queryOnce,
                    color: colorScheme.primary,
                    child: scroll,
                  );
                }
                return scroll;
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

  /// 监控状态卡（整行）：状态与按钮在同一行垂直居中，按钮靠右
  ///
  /// [viewOnly] 为 true（“仅查看与管理”工作模式）时：状态圆点、状态文字与
  /// 启动/停止监控按钮全部不显示，但“立即查询”按钮仍留在原来的位置上——
  /// 用等尺寸的透明占位保住它的坐标，保证两种模式下按钮位置完全一致。
  Widget _buildMonitorCard(
    MonitorStatus status,
    _DashMetrics metrics, {
    bool viewOnly = false,
    bool compact = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    if (compact) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!viewOnly) ...[
              Row(
                children: [
                  PulsingStatusDot(active: status.isRunning),
                  const SizedBox(width: 10),
                  Text(
                    status.isRunning ? '监控运行中' : '监控已停止',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: status.isRunning
                          ? AppTheme.success
                          : colorScheme.onSurface.withValues(alpha: .5),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            Row(
              children: [
                Expanded(
                  child: FeatureGate(
                    flag: FeatureGateService.flag1002QueryOnce,
                    child: _ControlButton(
                      icon: _isQuerying ? null : Icons.search_rounded,
                      label: _isQuerying ? '查询中…' : '立即查询',
                      color: colorScheme.primary,
                      loading: _isQuerying,
                      expanded: true,
                      onTap: _isQuerying ? null : _queryOnce,
                    ),
                  ),
                ),
                if (!viewOnly) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: _ControlButton(
                      icon: status.isRunning
                          ? Icons.stop_rounded
                          : Icons.play_arrow_rounded,
                      label: status.isRunning ? '停止监控' : '启动监控',
                      color: status.isRunning
                          ? AppTheme.error
                          : AppTheme.success,
                      loading: _isTogglingMonitor,
                      expanded: true,
                      onTap: _isTogglingMonitor ? null : _toggleMonitor,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    }

    // 监控状态行不再套白底卡片：状态与按钮直接落在页面背景上，
    // 只靠文字颜色与两枚带浅色底的按钮区分层级。
    // 去掉卡片后需要自行补足上下留白，否则与标题、最新出分卡贴得过紧。
    return Container(
      margin: EdgeInsets.symmetric(vertical: metrics.monitorMargin),
      constraints: const BoxConstraints(minHeight: 56),
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          if (!viewOnly) ...[
            PulsingStatusDot(active: status.isRunning),
            const SizedBox(width: 12),
            Text(
              status.isRunning ? '监控运行中' : '监控已停止',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: status.isRunning
                    ? AppTheme.success
                    : colorScheme.onSurface.withValues(alpha: .5),
              ),
            ),
          ],
          const Spacer(),
          // Flag-1002：立即查询按钮可被远程静默下线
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
          const SizedBox(width: 10),
          // 仅查看模式下启动/停止监控没有意义：占位保留尺寸，按钮本身不可见，
          // 也不会响应点击。
          Visibility(
            visible: !viewOnly,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: _ControlButton(
              icon: status.isRunning
                  ? Icons.stop_rounded
                  : Icons.play_arrow_rounded,
              label: status.isRunning ? '停止监控' : '启动监控',
              color: status.isRunning ? AppTheme.error : AppTheme.success,
              loading: _isTogglingMonitor,
              onTap: _isTogglingMonitor ? null : _toggleMonitor,
            ),
          ),
        ],
      ),
    );
  }

  /// “最新出分”卡：展示最近一次成绩（或排名）变动的结构化内容。
  /// 数据源：后端 recent_change.json（courses 为结构化课程数组）。
  Widget _buildLatestCard(
    AsyncValue<List<GradeCourse>> gradesAsync,
    _DashMetrics metrics, {
    bool compact = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final settings = ref.read(settingsProvider);
    final tinyColor = cs.onSurface.withValues(alpha: .3);
    final change = _latestChange;

    final entries = _parseEntries(change, gradesAsync.asData?.value);
    final at = (change?['at'] ?? '').toString();

    // 小标题：1 门=课程名；2 门=“课程名 等 2 门”；3 门以上=n 门课程有更新
    String subtitle;
    String body;
    var tagText = '最新出分';
    var tagColor = AppTheme.success;
    var empty = false;

    if (entries.isNotEmpty) {
      // 课程总数优先取后端 courseCount（courses 已按 6 条截断）
      final rawCount = change?['courseCount'];
      var n = rawCount is int && rawCount > 0 ? rawCount : entries.length;
      // courses 可能因后端截断少于 courseCount，展示时不能超过实际条数
      if (n > entries.length && entries.length < 3) n = entries.length;
      if (n == 1) {
        subtitle = entries.first.name;
        body = _entryLine(entries.first, withName: false);
      } else if (n == 2) {
        subtitle = '${entries.first.name} 等 2 门';
        body =
            '${_entryLine(entries[0], withName: true)}\n'
            '${_entryLine(entries[1], withName: true)}';
      } else {
        subtitle = '$n 门课程有更新';
        body = '多门成绩更新，请前往“成绩单”页面查看具体情况';
      }
    } else if (change != null) {
      // 排名等其他变动，或后端尚未提供结构化字段时的兼容展示
      final raw = (change['title'] ?? '').toString();
      final idx = raw.indexOf('：');
      subtitle = idx >= 0
          ? raw.substring(idx + 1)
          : (raw.isEmpty ? '成绩与排名更新' : raw);
      final msg = (change['message'] ?? '').toString();
      body = msg.isEmpty ? '详情见“成绩单”' : msg.replaceAll('\n', '；');
    } else {
      empty = true;
      tagText = '暂无更新';
      tagColor = cs.onSurface.withValues(alpha: .45);
      final latest = _latestCourse(gradesAsync.asData?.value);
      if (latest == null) {
        subtitle = settings.username.isEmpty ? '请先在设置中配置账户' : '暂无成绩数据';
        body = '完成监控配置后，成绩与排名变动会第一时间展示在这里';
      } else {
        subtitle = latest.kcname;
        body = _entryLine(
          _LatestEntry(
            name: latest.kcname,
            gpa: _avgGpaOf(latest),
            daily: latest.cjxm1,
            finalScore: latest.cjxm3,
            weighted: latest.zcj,
          ),
          withName: false,
        );
      }
    }

    return GlassCard(
      // 仪表板整页保持更大的组合圆角，与下方统计卡组同一套轮廓。
      borderRadius: AppShape.cornerHero,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 18 : 26,
        vertical: compact ? 14 : metrics.latestPadV,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _TagChip(tagText, tagColor),
              const Spacer(),
              // 右上角：跳转成绩单页（蓝色文字按钮，无药丸形态）
              TextButton(
                onPressed: () => requestNav(AppNavTarget.grades),
                style: TextButton.styleFrom(
                  foregroundColor: cs.primary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 2,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  '查看完整成绩 →',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: cs.primary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 14),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 19 : 22,
              fontWeight: FontWeight.w800,
              color: cs.onSurface,
            ),
          ),
          SizedBox(height: compact ? 6 : 8),
          Text(
            body,
            // 高度紧张时收到 2–3 行：正文是固定字号的整块文本，
            // 只压留白腾不出足够空间。
            maxLines: compact ? 2 : metrics.bodyMaxLines,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 13 : 14,
              height: compact ? 1.5 : 1.6,
              color: empty ? cs.onSurface.withValues(alpha: .45) : cs.onSurface,
            ),
          ),
          if (at.isNotEmpty) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                at,
                style: TextStyle(fontSize: 11.5, color: tinyColor),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 单门成绩正文：绩点 / 平时成绩 / 期末成绩 / 加权成绩
  String _entryLine(_LatestEntry e, {required bool withName}) {
    final prefix = withName ? '${e.name}： ' : '';
    return '$prefix绩点：${e.gpa}   平时成绩：${_dashIfEmpty(e.daily)}   '
        '期末成绩：${_dashIfEmpty(e.finalScore)}   加权成绩：${_dashIfEmpty(e.weighted)}';
  }

  String _dashIfEmpty(String v) => v.trim().isEmpty ? '-' : v.trim();

  /// 平均学分绩点（Σ学分绩点 ÷ Σ学分，单课即 jd/xf），最高 4.0
  String _avgGpaOf(GradeCourse c) {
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
        .reduce((a, b) => b.compareTo(a) > 0 ? b : a);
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
              Expanded(
                flex: 6,
                child: _statHeader(tile, cs, compact: compact),
              ),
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
              fontWeight: FontWeight.w600,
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
      color: AppShape.groupFill(Theme.of(context).colorScheme),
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
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
    ),
  );
}

class _ControlButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  final bool loading;
  final bool expanded;
  const _ControlButton({
    this.icon,
    required this.label,
    required this.color,
    this.onTap,
    this.loading = false,
    this.expanded = false,
  });
  @override
  Widget build(BuildContext c) => Material(
    color: color.withValues(alpha: .1),
    borderRadius: expanded ? BorderRadius.circular(999) : AppShape.inner,
    child: InkWell(
      onTap: onTap,
      borderRadius: expanded ? BorderRadius.circular(999) : AppShape.inner,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 16,
          vertical: expanded ? 12 : 10,
        ),
        child: Row(
          mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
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
                fontWeight: FontWeight.w600,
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
