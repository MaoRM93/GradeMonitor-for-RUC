import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../backend/service/activities/activity_demo_data.dart';
import '../../backend/service/activities/activity_filter.dart';
import '../../backend/service/activities/activity_models.dart';
import '../../backend/service/activities/activity_service.dart';
import '../../backend/service/activities/activity_time.dart';
import '../../backend/service/activities/activity_transport.dart';
import '../../backend/service/career_lectures/career_lecture_models.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/platform_info.dart';
import '../../providers/activities_provider.dart';
import '../../providers/career_lectures_provider.dart';
import '../../providers/settings_provider.dart';
import '../../widgets/collapsing_top_bar.dart';
import '../../widgets/section_switch.dart';
import '../../widgets/toast_host.dart';
import '../progress/policy_points.dart';
import '../auth/v_reauth_dialog.dart';
import '../../backend/auth/unified_auth_service.dart';
import '../career_lectures/career_lectures_page.dart';
import '../career_practice/career_practice_tab.dart';
import 'activity_card_layout.dart';
import 'activity_common_widgets.dart';
import 'activity_detail_page.dart';

/// 页面级服务覆盖（测试/演示注入 fake service，不触碰全局 provider）。
final activityPageServiceProvider = Provider<ActivityService>(
  (ref) => throw UnimplementedError(),
);

/// 供外层（导航 / LocalBackend 调度）复用的活动发现页入口。
class ActivitiesPage extends StatelessWidget {
  const ActivitiesPage({
    super.key,
    this.service,
    this.embedded = false,
    this.onScanQr,
    this.onOpenOfficial,
    this.onOpenCareerOfficial,
    this.headerTrailingActions,
    this.autoRefresh = true,
    this.initialTab = 0,
    this.showDemoData = false,
    this.allowDemoFallback = false,
  });

  /// 可选注入服务；为空时使用全局生产 activityServiceProvider。
  final ActivityService? service;

  /// 仅当显式开启且处于离线无缓存时允许回退只读演示数据（生产默认关闭）。
  final bool allowDemoFallback;

  /// 嵌入外层页面时去掉最外层 Scaffold。
  final bool embedded;

  /// 扫码签到入口，默认 null 时不显示。
  final void Function(String aid)? onScanQr;

  /// 覆盖打开官方页面的行为（默认 url_launcher 外部浏览器）。
  final void Function(String aid)? onOpenOfficial;

  /// 覆盖职业平台的系统浏览器跳转（测试可注入）；不经过学务官网页。
  final void Function(String aid)? onOpenCareerOfficial;

  /// 标题栏右侧附加操作。
  final List<Widget>? headerTrailingActions;

  /// 默认 false：只读本地缓存；true 时首帧后主动刷新一次（需 transport）。
  final bool autoRefresh;

  /// 0 形策讲座 / 1 职业实践 / 2 我的成绩。
  final int initialTab;

  /// 无缓存时展示内置演示数据（不写盘、不发请求）。
  final bool showDemoData;

  @override
  Widget build(BuildContext context) {
    final body = _ActivityScope(
      service: service,
      showDemoData: showDemoData,
      child: ActivitySectionPage(
        embedded: embedded,
        onScanQr: onScanQr,
        onOpenOfficial: onOpenOfficial,
        onOpenCareerOfficial: onOpenCareerOfficial,
        headerTrailingActions: headerTrailingActions,
        autoRefresh: autoRefresh,
        initialTab: initialTab,
        allowDemoFallback: allowDemoFallback,
      ),
    );
    if (embedded) {
      return EmbeddedContentNavigator(child: body);
    }
    return Scaffold(body: SafeArea(child: body));
  }
}

class EmbeddedContentNavigator extends StatefulWidget {
  const EmbeddedContentNavigator({required this.child});
  final Widget child;

  @override
  State<EmbeddedContentNavigator> createState() =>
      EmbeddedContentNavigatorState();
}

class EmbeddedContentNavigatorState extends State<EmbeddedContentNavigator> {
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  late final ValueNotifier<Widget> _rootChild = ValueNotifier<Widget>(
    widget.child,
  );
  late final _NestedNavObserver _observer = _NestedNavObserver(_onStackChanged);
  bool _canPopNested = false;

  void _onStackChanged(bool canPop) {
    if (!mounted || _canPopNested == canPop) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _canPopNested != canPop) {
        setState(() => _canPopNested = canPop);
      }
    });
  }

  @override
  void didUpdateWidget(covariant EmbeddedContentNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rootChild.value = widget.child;
  }

  @override
  void dispose() {
    _rootChild.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_canPopNested,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _navKey.currentState?.maybePop();
        }
      },
      child: HeroControllerScope.none(
        child: Navigator(
          key: _navKey,
          observers: [_observer],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => ValueListenableBuilder<Widget>(
              valueListenable: _rootChild,
              builder: (_, child, _) => child,
            ),
          ),
        ),
      ),
    );
  }
}

class _NestedNavObserver extends NavigatorObserver {
  _NestedNavObserver(this.onCanPopChanged);
  final ValueChanged<bool> onCanPopChanged;

  void _notify() {
    onCanPopChanged(navigator?.canPop() ?? false);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _notify();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _notify();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _notify();
}

/// 讲座与活动主页面：形策讲座 / 职业实践 / 我的成绩。
/// 入口由 FeatureGate Flag-1105 管控；内部自行按 Flag-1106..1108 裁剪能力。
class ActivitySectionPage extends StatelessWidget {
  const ActivitySectionPage({
    super.key,
    this.embedded = false,
    this.onScanQr,
    this.onOpenOfficial,
    this.onOpenCareerOfficial,
    this.headerTrailingActions,
    this.autoRefresh = true,
    this.initialTab = 0,
    this.allowDemoFallback = false,
  });

  final bool embedded;
  final void Function(String aid)? onScanQr;
  final void Function(String aid)? onOpenOfficial;
  final void Function(String aid)? onOpenCareerOfficial;
  final List<Widget>? headerTrailingActions;
  final bool autoRefresh;
  final int initialTab;

  /// 离线且无本地缓存时回退演示数据（只读，不写盘、不发请求）。
  final bool allowDemoFallback;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Map<String, bool>>(
      valueListenable: FeatureGateService.instance.states,
      builder: (context, gates, _) {
        final enabled = gates[FeatureGateService.flag1105Activities] ?? true;
        if (!enabled) return const SizedBox.shrink();
        final shell = _ActivityShell(
          embedded: embedded,
          onScanQr: onScanQr,
          onOpenOfficial: onOpenOfficial,
          onOpenCareerOfficial: onOpenCareerOfficial,
          headerTrailingActions: headerTrailingActions,
          autoRefresh: autoRefresh,
          initialTab: initialTab,
          allowDemoFallback: allowDemoFallback,
          gates: gates,
        );
        if (isCompactLayout(context)) return shell;
        return Navigator(
          onGenerateRoute: (_) =>
              MaterialPageRoute<void>(builder: (_) => shell),
        );
      },
    );
  }
}

/// 兼容别名。
typedef ActivityPage = ActivitiesPage;

class _ActivityScope extends ConsumerWidget {
  const _ActivityScope({
    required this.service,
    required this.showDemoData,
    required this.child,
  });
  final ActivityService? service;
  final bool showDemoData;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final injected = service;
    if (injected == null && !showDemoData) {
      return child;
    }
    final resolved = injected ?? _demoService();
    return ProviderScope(
      overrides: [activityPageServiceProvider.overrideWithValue(resolved)],
      child: child,
    );
  }

  ActivityService _demoService() {
    return ActivityService(
      useDemoData: true,
      clock: ActivityDemoData.demoNow,
      storeDir: '',
    );
  }
}

class _ActivityShell extends ConsumerStatefulWidget {
  const _ActivityShell({
    required this.embedded,
    required this.onScanQr,
    required this.onOpenOfficial,
    required this.onOpenCareerOfficial,
    required this.headerTrailingActions,
    required this.autoRefresh,
    required this.initialTab,
    required this.allowDemoFallback,
    required this.gates,
  });
  final bool embedded;
  final void Function(String aid)? onScanQr;
  final void Function(String aid)? onOpenOfficial;
  final void Function(String aid)? onOpenCareerOfficial;
  final List<Widget>? headerTrailingActions;
  final bool autoRefresh;
  final int initialTab;
  final bool allowDemoFallback;
  final Map<String, bool> gates;

  @override
  ConsumerState<_ActivityShell> createState() => _ActivityShellState();
}

class _ActivityShellState extends ConsumerState<_ActivityShell>
    with TickerProviderStateMixin {
  late final TabController _tabs;
  ActivityController? _localController;
  late ActivityController _controller;
  late ActivityService _service;
  late final CareerLectureController _careerController;
  bool _careerSelected = false;
  final _careerEnabled = UnifiedAuthService.instance.careerEnabled;
  void _careerChanged() {
    if (!mounted) return;
    setState(() => _careerSelected = false);
    _activateCareerIfSelected();
  }

  /// 显式开启演示模式时持有的内存演示服务；生产流程永不创建。
  ActivityService? _demoService;

  String? _lastToastMessage;

  void _notifyActivityStatus(ActivityState state) {
    final message = state.error ?? state.warning;
    if (_lastToastMessage == message) return;
    _lastToastMessage = message;
    if (message == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _lastToastMessage == message) ToastHost().show(message);
    });
  }

  bool get _qrEnabled => _gate(FeatureGateService.flag1109QrRecognition);
  bool get _conflictEnabled =>
      _gate(FeatureGateService.flag1111ConflictDetection);

  @override
  void initState() {
    super.initState();
    const tabCount = 3;
    _tabs = TabController(
      length: tabCount,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, tabCount - 1),
    );
    _tabs.addListener(_onTabChanged);
    _careerEnabled.addListener(_careerChanged);
    _careerController = ref.read(careerLectureControllerProvider.notifier);
    ref.listenManual(careerLectureControllerProvider, (_, _) {
      if (mounted) setState(() {});
    });
    _activateCareerIfSelected();
    final injected = _maybeInjected(ref);
    if (injected != null) {
      _service = injected;
      _localController = ActivityController(
        service: _service,
        gateEnabled: _gate,
      );
      _controller = _localController!;
    } else {
      _controller = ref.read(activityControllerProvider.notifier);
      _service = _controller.service;
    }
    _maybeEnterDemoFallback();
    _loadEntryPosters();
  }

  void _onTabChanged() {
    if (!mounted) return;
    setState(() {});
    _activateCareerIfSelected();
    if (_tabs.index == 0) {
      _loadEntryPosters();
    }
  }

  /// 仅当职业讲座成为当前页时发起第一次读取；切换其他标签不轮询。
  void _activateCareerIfSelected() {
    final selected = _tabs.index == 1;
    if (selected == _careerSelected) return;
    _careerSelected = selected;
    if (!selected) return;
    // 首次进入或门禁切换重建页签时，不能在 initState/didUpdateWidget 内改 provider。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _tabs.index != 1) return;
      if (_careerEnabled.value) _careerController.enter();
    });
  }

  static const Duration _autoRefreshInterval = Duration(minutes: 30);

  void _loadEntryPosters() {
    final controller = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(controller, _controller)) return;
      final state = controller.current;
      final activities = state.activities;
      final lastRefresh = state.lastRefreshAt;
      final isStale = lastRefresh == null ||
          controller.service.clock().difference(lastRefresh) >=
              _autoRefreshInterval;
      final canRefresh = controller.service.useDemoData ||
          (widget.autoRefresh && !controller.service.isOffline);
      if (canRefresh && (activities.isEmpty || isStale)) {
        unawaited(controller.refresh(preloadListPosters: true));
      } else if (activities.isNotEmpty) {
        unawaited(controller.service.preloadPosters(activities));
      }
    });
  }

  /// 仅当显式开启 allowDemoFallback 且无缓存无传输时使用只读演示数据。
  void _maybeEnterDemoFallback() {
    if (!widget.allowDemoFallback) return;
    if (!_service.isOffline || _service.useDemoData) return;
    final state = _controller.current;
    if (state.hasData) return;
    if (!state.filter.isEmpty || state.personalGoal != null) return;
    final sub = state.subscription;
    if (sub.reminderAids.isNotEmpty || sub.joinedAids.isNotEmpty) return;
    final demo = ActivityService(
      useDemoData: true,
      clock: ActivityDemoData.demoNow,
      storeDir: '',
      inMemoryStore: true,
    );
    _demoService = demo;
    _controller.adoptDemoData(demo);
    _service = demo;
  }

  ActivityService? _maybeInjected(WidgetRef ref) {
    try {
      return ref.read(activityPageServiceProvider);
    } catch (_) {
      return null;
    }
  }

  bool _gate(String flag) => widget.gates[flag] ?? true;

  @override
  void dispose() {
    _tabs.removeListener(_onTabChanged);
    _careerEnabled.removeListener(_careerChanged);
    _tabs.dispose();
    _localController?.dispose();
    _demoService?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 非注入模式下同步全局 activityControllerProvider（账号切换时自动切换控制器）。
    if (_localController == null) {
      final global = ref.watch(activityControllerProvider.notifier);
      if (!identical(global, _controller)) {
        _controller = global;
        _service = global.service;
        _loadEntryPosters();
      }
    }
    final scheme = Theme.of(context).colorScheme;
    final compact = isCompactLayout(context);
    final hPad = _activityHorizontalPad(context);
    final topPad = compact
        ? (MediaQuery.paddingOf(context).top + 24).clamp(46.0, double.infinity)
        : 44.0;
    final effectiveOnScanQr = _qrEnabled ? widget.onScanQr : null;
    bool onCareerTab() => _tabs.index == 1;

    return AnimatedBuilder(
      animation: _controller.listenable,
      builder: (context, _) {
        final current = _controller.current;
        _notifyActivityStatus(current);
        final headerTrailing = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (effectiveOnScanQr != null && !onCareerTab())
              IconButton(
                tooltip: '扫码签到',
                icon: const Icon(Icons.qr_code_scanner_rounded),
                onPressed: () => effectiveOnScanQr(current.selectedAid ?? ''),
              ),
            ...?widget.headerTrailingActions,
            AnimatedBuilder(
              animation: _careerController.listenable,
              builder: (context, _) {
                final career = _careerController.current;
                final active = onCareerTab();
                if (active && !_careerEnabled.value) {
                  return const SizedBox.shrink();
                }
                final busy = active
                    ? career.loading || career.refreshing
                    : current.refreshing;
                final hasKeyword = active
                    ? career.keyword.trim().isNotEmpty
                    : current.filter.keyword.trim().isNotEmpty;
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '刷新',
                      icon: busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded),
                      onPressed: busy
                          ? null
                          : () => active
                                ? _careerController.refresh()
                                : _controller.refresh(preloadListPosters: true),
                    ),
                    if (_tabs.index != 2)
                      IconButton(
                        tooltip: '搜索讲座',
                        icon: const Icon(Icons.search_rounded),
                        color: hasKeyword ? scheme.primary : null,
                        onPressed: _openSearch,
                      ),
                  ],
                );
              },
            ),
          ],
        );

        final sectionSwitch = AnimatedBuilder(
          animation: _tabs,
          builder: (context, _) => SectionSwitch<int>(
            expand: true,
            scrollable: false,
            selected: _tabs.index,
            onSelected: _tabs.animateTo,
            sections: const [
              (value: 0, label: '形策讲座', icon: Icons.explore_outlined),
              (value: 1, label: '职业实践', icon: Icons.workspace_premium_outlined),
              (value: 2, label: '我的成绩', icon: Icons.event_available_rounded),
            ],
          ),
        );

        final tabBarView = TabBarView(
          controller: _tabs,
          children: [
            _DiscoverTab(
              controller: _controller,
              service: _service,
              conflictEnabled: _conflictEnabled,
              onOpenOfficial: _openOfficial,
              onScanQr: effectiveOnScanQr,
            ),
            if (!_careerEnabled.value)
              const Center(child: Text('请前往设置-高级内开启'))
            else
              CareerPracticeTab(
                lectureController: _careerController,
                onOpenOfficial: _openOfficialCareer,
                onLogin: _loginForLectures,
              ),
            _MineTab(
              controller: _controller,
              service: _service,
              gates: widget.gates,
              onOpenOfficial: _openOfficial,
              onScanQr: effectiveOnScanQr,
            ),
          ],
        );

        return ActivityPosterCacheScope(
          lookup: _service.peekPoster,
          revision: current.lastRefreshAt,
          fetch: _service.isOffline ? null : _service.fetchPoster,
          child: compact
              ? NestedScrollView(
                  headerSliverBuilder: (context, _) => [
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: CollapsingTopBarDelegate(
                        title: '学务中心',
                        topInset: MediaQuery.paddingOf(context).top,
                        horizontalPadding: hPad,
                        backgroundColor: Theme.of(
                          context,
                        ).scaffoldBackgroundColor,
                        titleColor: scheme.onSurface,
                        expandedHeight: 68,
                        collapsedHeight: 48,
                        expandedFontSize: 26,
                        collapsedFontSize: 18,
                        expandedBottomOffset: 8,
                        titleTrailing: _service.useDemoData
                            ? const Padding(
                                padding: EdgeInsets.only(left: 8),
                                child: _DemoBadge(),
                              )
                            : null,
                        trailing: headerTrailing,
                        revisionKey: (
                          _tabs.index,
                          current.refreshing,
                          current.filter.keyword,
                          _careerEnabled.value,
                        ),
                      ),
                    ),
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: PinnedSegmentBarDelegate(
                        height: 60,
                        backgroundColor: Theme.of(
                          context,
                        ).scaffoldBackgroundColor,
                        revisionKey: _tabs.index,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 8),
                          child: sectionSwitch,
                        ),
                      ),
                    ),
                  ],
                  body: tabBarView,
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(hPad, topPad, hPad, 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    '学务中心',
                                    style: TextStyle(
                                      fontSize: 28,
                                      fontWeight: FontWeight.w500,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                                if (_service.useDemoData) ...[
                                  const SizedBox(width: 8),
                                  const _DemoBadge(),
                                ],
                              ],
                            ),
                          ),
                          headerTrailing,
                        ],
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 12),
                      child: sectionSwitch,
                    ),
                    Expanded(child: tabBarView),
                  ],
                ),
        );
      },
    );
  }

  Future<void> _openSearch() async {
    final career = _tabs.index == 1;
    final controller = _controller;
    final careerController = _careerController;
    var query = career
        ? careerController.current.keyword
        : controller.current.filter.keyword;
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(career ? '搜索职业规划讲座' : '搜索讲座'),
        content: TextFormField(
          autofocus: true,
          initialValue: query,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: career ? '活动名称、关键词' : '讲座名称、主办方',
          ),
          onChanged: (value) => query = value,
          onFieldSubmitted: (value) => Navigator.of(context).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(''),
            child: const Text('清空'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(query.trim()),
            child: const Text('搜索'),
          ),
        ],
      ),
    );
    if (!mounted || result == null || !identical(controller, _controller)) {
      return;
    }
    if (career) {
      if (!identical(careerController, _careerController)) return;
      careerController.search(result);
      _tabs.animateTo(1);
      return;
    }
    controller.setFilter(controller.current.filter.copyWith(keyword: result));
    _tabs.animateTo(0);
  }

  Future<void> _loginForLectures() async {
    final account = ref.read(settingsProvider).username.trim();
    final completed = await showVReauthDialog(context, ref);
    if (!mounted ||
        completed != true ||
        ref.read(settingsProvider).username.trim() != account) {
      return;
    }
    await _careerController.retry();
  }

  Future<void> _openOfficialCareer(String id) async {
    final handler = widget.onOpenCareerOfficial;
    if (handler != null) {
      handler(id);
      return;
    }
    final ok = await launchCareerLectureOfficial(id);
    if (!mounted || ok) return;
    _snack('无法打开浏览器，请访问 ${careerLectureOfficialUri(id)}');
  }

  Future<void> _openOfficial(String aid) async {
    final handler = widget.onOpenOfficial;
    if (handler != null) {
      handler(aid);
      return;
    }
    if (aid.isEmpty) {
      final ok = await openActivityOfficialPage('');
      if (!mounted) return;
      if (!ok) {
        _snack(
          '无法打开浏览器，请手动访问 $activityOfficialOrigin$activityOfficialBasePath',
        );
      }
      return;
    }
    final ok = await openActivityOfficialPage(aid);
    if (!mounted) return;
    if (!ok) {
      _snack('无法打开浏览器，请访问 $activityOfficialOrigin$activityOfficialBasePath');
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ToastHost().show(text);
  }
}

/// 明确标注当前展示的是本地演示数据（非学校实时数据）。
class _DemoBadge extends StatelessWidget {
  const _DemoBadge();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('activities-demo-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '演示数据',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: scheme.onTertiaryContainer,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

// ====================== 发现 ======================

class _DiscoverTab extends StatefulWidget {
  const _DiscoverTab({
    required this.controller,
    required this.service,
    required this.conflictEnabled,
    required this.onOpenOfficial,
    this.onScanQr,
  });
  final ActivityController controller;
  final ActivityService service;
  final bool conflictEnabled;
  final void Function(String aid) onOpenOfficial;
  final void Function(String aid)? onScanQr;
  @override
  State<_DiscoverTab> createState() => _DiscoverTabState();
}

class _DiscoverTabState extends State<_DiscoverTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller.listenable,
      builder: (context, _) {
        final state = controller.current;
        final visible = controller.filteredActivities;
        return _buildBody(context, controller, state, visible);
      },
    );
  }

  Widget _buildBody(
    BuildContext context,
    ActivityController controller,
    ActivityState state,
    List<SchoolActivity> visible,
  ) {
    if (state.loading || (state.refreshing && state.activities.isEmpty)) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.activities.isEmpty) {
      return _EmptyState(
        icon: Icons.event_available_rounded,
        title: state.offline ? '暂无本地活动数据' : '暂无活动',
        hint: state.offline ? '点击刷新或在学务中心中查看' : '',
        actions: [
          FilledButton.icon(
            onPressed: () => controller.refresh(preloadListPosters: true),
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('刷新'),
          ),
          OutlinedButton.icon(
            onPressed: () => widget.onOpenOfficial(''),
            icon: const Icon(Icons.open_in_new_rounded),
            label: const Text('在学务中心中查看'),
          ),
        ],
      );
    }
    final hPad = _activityHorizontalPad(context);
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _QuickFilterBar(
            controller: controller,
            conflictEnabled: widget.conflictEnabled,
          ),
        ),
        if (visible.isEmpty)
          SliverToBoxAdapter(
            child: _EmptyState(
              icon: Icons.filter_alt_off_rounded,
              title: '没有符合条件的活动',
              hint: '',
              actions: [
                OutlinedButton(
                  onPressed: () => _clearFilters(controller),
                  child: const Text('清除筛选'),
                ),
              ],
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 24),
            sliver: SliverLayoutBuilder(
              builder: (context, sliver) {
                // 还原 SliverPadding 左右边距，让列数阈值对齐可用宽度。
                final cross = activityGridColumns(
                  sliver.crossAxisExtent + hPad * 2,
                );
                if (cross == 1) {
                  return SliverList(
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final a = visible[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: ActivityCard(
                          key: ValueKey('activity-card-${a.aid}'),
                          activity: a,
                          controller: controller,
                          service: widget.service,
                          selected: state.selectedAid == a.aid,
                          horizontal: true,
                          onOpenOfficial: widget.onOpenOfficial,
                          onTap: () => _openDetail(context, controller, a),
                        ),
                      );
                    }, childCount: visible.length),
                  );
                }
                return SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cross,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    mainAxisExtent: activityCardMainAxisExtent(context),
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final a = visible[index];
                    return ActivityCard(
                      key: ValueKey('activity-card-${a.aid}'),
                      activity: a,
                      controller: controller,
                      service: widget.service,
                      selected: state.selectedAid == a.aid,
                      onOpenOfficial: widget.onOpenOfficial,
                      onTap: () => _openDetail(context, controller, a),
                    );
                  }, childCount: visible.length),
                );
              },
            ),
          ),
        if (controller.canLoadMore)
          SliverToBoxAdapter(
            child: Center(
              child: TextButton(
                onPressed: state.refreshing
                    ? null
                    : () => controller.loadMore(preloadListPosters: true),
                child: Text(state.refreshing ? '加载中…' : '加载更多'),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _openDetail(
    BuildContext context,
    ActivityController controller,
    SchoolActivity activity,
  ) async {
    unawaited(controller.selectAndLoad(activity.aid));
    await Navigator.of(context, rootNavigator: isCompactLayout(context)).push(
      MaterialPageRoute<void>(
        builder: (_) => ActivityDetailPage(
          activity: activity,
          controller: controller,
          service: widget.service,
          onOpenOfficial: widget.onOpenOfficial,
          onScanQr: widget.onScanQr,
        ),
      ),
    );
    if (controller.current.selectedAid == activity.aid) {
      controller.select(null);
    }
  }

  void _clearFilters(ActivityController controller) {
    controller.setFilter(ActivityFilter.empty);
  }
}

double _activityHorizontalPad(BuildContext context) =>
    isCompactLayout(context) ? 16.0 : 28.0;

/// 根据可用宽度决定列数：>=1440 5 列, >=1120 4 列, >=840 3 列, 否则 1 列。
int activityGridColumns(double width) {
  if (width >= 1440) return 5;
  if (width >= 1120) return 4;
  if (width >= 840) return 3;
  return 1;
}

double activityCardAspectRatio(int columns) {
  // 横向卡片布局：左侧 96x134 海报 + 右侧信息与底部按钮。
  switch (columns) {
    case 5:
      return 1.40;
    case 4:
      return 1.42;
    case 3:
      return 1.45;
    default:
      return 1.35;
  }
}

double activityCardMainAxisExtent(BuildContext context) {
  final scale = MediaQuery.textScalerOf(context).scale(1.0);
  final extra = scale > 1.0 ? (scale - 1.0).clamp(0.0, 1.0) * 110.0 : 0.0;
  return 188.0 + extra;
}

// ====================== 搜索与快捷筛选 ======================

class _QuickFilterBar extends StatelessWidget {
  const _QuickFilterBar({
    required this.controller,
    required this.conflictEnabled,
  });
  final ActivityController controller;
  final bool conflictEnabled;

  @override
  Widget build(BuildContext context) {
    final filter = controller.current.filter;
    final hPad = _activityHorizontalPad(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            if (filter.keyword.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: SizedBox(
                  height: _kFilterChipHeight,
                  child: InputChip(
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Text(
                        filter.keyword,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    onDeleted: () =>
                        controller.setFilter(filter.copyWith(keyword: '')),
                  ),
                ),
              ),
            _FilterChipX(
              label: '形势与政策类',
              selected: filter.category == '形势与政策',
              onTap: () => controller.setFilter(
                filter.copyWith(
                  category: filter.category == '形势与政策' ? null : '形势与政策',
                ),
              ),
            ),
            _FilterChipX(
              label: '可报名',
              selected: filter.availableOnly,
              onTap: () => controller.setFilter(
                filter.copyWith(availableOnly: !filter.availableOnly),
              ),
            ),
            _FilterChipX(
              label: '有积分',
              selected: filter.withScore,
              onTap: () => controller.setFilter(
                filter.copyWith(withScore: !filter.withScore),
              ),
            ),
            if (conflictEnabled)
              _FilterChipX(
                label: '无冲突',
                selected: filter.conflictFree,
                onTap: () => controller.setFilter(
                  filter.copyWith(conflictFree: !filter.conflictFree),
                ),
              ),
            SizedBox(
              height: _kFilterChipHeight,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  maximumSize: const Size(double.infinity, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _openMoreFilters(context),
                icon: const Icon(Icons.tune_rounded, size: 17),
                label: const Text('更多筛选'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openMoreFilters(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _MoreFiltersSheet(controller: controller),
    );
  }
}

const double _kFilterChipHeight = 36;

class _FilterChipX extends StatelessWidget {
  const _FilterChipX({
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: SizedBox(
        height: _kFilterChipHeight,
        child: FilterChip(
          label: Text(label),
          selected: selected,
          onSelected: (_) => onTap(),
          showCheckmark: false,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }
}

class _MoreFiltersSheet extends StatefulWidget {
  const _MoreFiltersSheet({required this.controller});
  final ActivityController controller;
  @override
  State<_MoreFiltersSheet> createState() => _MoreFiltersSheetState();
}

class _MoreFiltersSheetState extends State<_MoreFiltersSheet> {
  late ActivityFilter _f;

  ActivityTimeScope get _timeScope => _f.timeScope;

  @override
  void initState() {
    super.initState();
    _f = widget.controller.current.filter;
  }

  @override
  Widget build(BuildContext context) {
    final acts = widget.controller.current.activities;
    final categories = <String>{
      for (final a in acts)
        if (a.category.isNotEmpty) a.category,
    }.toList();
    final campuses = <String>{
      for (final a in acts)
        if (a.campus.isNotEmpty) a.campus,
    }.toList();
    final sponsors = <String>{
      for (final a in acts)
        if (a.sponsors.isNotEmpty) a.sponsors,
    }.toList();
    return SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        maxChildSize: 0.92,
        minChildSize: 0.5,
        builder: (ctx, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '筛选',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    _f = ActivityFilter.empty;
                  }),
                  child: const Text('重置'),
                ),
              ],
            ),
            _sectionTitle(context, '时间'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                _choice(
                  context,
                  '不限',
                  _timeScope == ActivityTimeScope.all,
                  () => setState(
                    () => _f = _f.copyWith(timeScope: ActivityTimeScope.all),
                  ),
                ),
                _choice(
                  context,
                  '今天',
                  _timeScope == ActivityTimeScope.today,
                  () => setState(
                    () => _f = _f.copyWith(timeScope: ActivityTimeScope.today),
                  ),
                ),
                _choice(
                  context,
                  '近七天',
                  _timeScope == ActivityTimeScope.nextSevenDays,
                  () => setState(
                    () => _f = _f.copyWith(
                      timeScope: ActivityTimeScope.nextSevenDays,
                    ),
                  ),
                ),
              ],
            ),
            if (categories.isNotEmpty) ...[
              _sectionTitle(context, '类别'),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _choice(
                    context,
                    '不限',
                    _f.category == null,
                    () => setState(() => _f = _f.copyWith(category: null)),
                  ),
                  for (final c in categories)
                    _choice(
                      context,
                      c,
                      _f.category == c,
                      () => setState(
                        () => _f = _f.copyWith(
                          category: _f.category == c ? null : c,
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (campuses.isNotEmpty) ...[
              _sectionTitle(context, '校区'),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _choice(
                    context,
                    '不限',
                    _f.campus == null,
                    () => setState(() => _f = _f.copyWith(campus: null)),
                  ),
                  for (final c in campuses)
                    _choice(
                      context,
                      c,
                      _f.campus == c,
                      () => setState(
                        () =>
                            _f = _f.copyWith(campus: _f.campus == c ? null : c),
                      ),
                    ),
                ],
              ),
            ],
            if (sponsors.isNotEmpty) ...[
              _sectionTitle(context, '主办方'),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _choice(
                    context,
                    '不限',
                    _f.sponsor == null,
                    () => setState(() => _f = _f.copyWith(sponsor: null)),
                  ),
                  for (final s in sponsors)
                    _choice(
                      context,
                      s,
                      _f.sponsor == s,
                      () => setState(
                        () => _f = _f.copyWith(
                          sponsor: _f.sponsor == s ? null : s,
                        ),
                      ),
                    ),
                ],
              ),
            ],
            _sectionTitle(context, '最低积分'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                _choice(
                  context,
                  '不限',
                  _f.minScore == null,
                  () => setState(() => _f = _f.copyWith(minScore: null)),
                ),
                for (final s in const [0.5, 1.0, 2.0, 5.0])
                  _choice(
                    context,
                    '${activityScoreText(s)} 分',
                    _f.minScore == s,
                    () => setState(
                      () => _f = _f.copyWith(
                        minScore: _f.minScore == s ? null : s,
                      ),
                    ),
                  ),
              ],
            ),
            _sectionTitle(context, '开放状态'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                _choice(
                  context,
                  '不限',
                  _f.registrationState == null,
                  () =>
                      setState(() => _f = _f.copyWith(registrationState: null)),
                ),
                for (final st in const [
                  RegistrationState.available,
                  RegistrationState.full,
                  RegistrationState.notOpen,
                  RegistrationState.registered,
                  RegistrationState.closed,
                  RegistrationState.restricted,
                  RegistrationState.waitlisted,
                ])
                  _choice(
                    context,
                    activityRegistrationLabel(st),
                    _f.registrationState == st,
                    () => setState(
                      () => _f = _f.copyWith(
                        registrationState: _f.registrationState == st
                            ? null
                            : st,
                      ),
                    ),
                  ),
              ],
            ),
            _sectionTitle(context, '排序'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final s in ActivitySortOrder.values)
                  _choice(
                    context,
                    activitySortLabel(s),
                    _f.sort == s,
                    () => setState(() => _f = _f.copyWith(sort: s)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      widget.controller.setFilter(_f);
                      Navigator.of(context).maybePop();
                    },
                    child: const Text('应用'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      widget.controller.setFilter(_f);
                      widget.controller.saveSubscription();
                      Navigator.of(context).maybePop();
                      ToastHost().show('订阅已保存');
                    },
                    child: const Text('保存订阅'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Text(
      text,
      style: Theme.of(
        context,
      ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w500),
    ),
  );

  Widget _choice(
    BuildContext context,
    String label,
    bool selected,
    VoidCallback onTap,
  ) => ChoiceChip(
    label: Text(label),
    selected: selected,
    onSelected: (_) => onTap(),
    showCheckmark: false,
    visualDensity: VisualDensity.compact,
  );
}

String activityScoreText(double score) => formatActivityScore(score);

// ====================== 活动卡片 ======================

class ActivityCard extends StatelessWidget {
  const ActivityCard({
    super.key,
    required this.activity,
    required this.controller,
    required this.service,
    required this.selected,
    required this.onOpenOfficial,
    this.horizontal = false,
    this.onTap,
  });
  final SchoolActivity activity;
  final ActivityController controller;
  final ActivityService service;
  final bool selected;
  final void Function(String aid) onOpenOfficial;

  /// 兼容旧调用参数；桌面与窄屏现在统一使用移动卡片尺寸。
  final bool horizontal;

  /// 覆盖卡片点击（直接进入独立详情页）。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final timeRange = horizontal
        ? formatBeijingRange(activity.startTime, activity.endTime)
        : formatBeijingCardRange(activity.startTime, activity.endTime);
    final meta = joinActivityMeta([
      if (activity.category.isNotEmpty) activity.category,
      if (activity.partakeScore != null)
        '参与分 ${activityScoreText(activity.partakeScore!)}',
    ]);
    return ActivityCardLayout(
      posterUrl: activity.posterUrl,
      title: activity.name,
      auxiliary: meta,
      timeRange: timeRange,
      location: activity.location,
      selected: selected,
      onTap: onTap ?? () => unawaited(controller.selectAndLoad(activity.aid)),
      footer: _RegistrationAction(
        activity: activity,
        controller: controller,
        service: service,
        onOpenOfficial: onOpenOfficial,
        onOpenDetail: onTap,
      ),
    );
  }
}

class _RegistrationAction extends StatelessWidget {
  const _RegistrationAction({
    required this.activity,
    required this.controller,
    required this.service,
    required this.onOpenOfficial,
    this.onOpenDetail,
  });
  final SchoolActivity activity;
  final ActivityController controller;
  final ActivityService service;
  final void Function(String aid) onOpenOfficial;
  final VoidCallback? onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final state = activity.effectiveRegistrationState;
    VoidCallback? action;
    String label;
    var filled = true;
    switch (state) {
      case RegistrationState.available:
        label = '查看详情';
        action = onOpenDetail ?? () => _openOfficial(activity.aid);
      case RegistrationState.notOpen:
        label = '未开放 提醒我';
        final on = controller.isReminderOn(activity.aid);
        filled = on;
        label = on ? '已设提醒' : '未开放 提醒我';
        action = () => toggleLectureReminder(context, controller, activity);
      case RegistrationState.full:
        final on = controller.isWaitlistOn(activity.aid);
        label = on ? '候补中' : '候补';
        filled = on;
        action = () => toggleLectureReminder(context, controller, activity);
      case RegistrationState.registered:
        label = '已报名';
        action = () => _showRegistration(context);
      case RegistrationState.closed:
        label = '已截止';
        action = null;
      case RegistrationState.restricted:
        label = '资格受限 查看要求';
        filled = false;
        action = () => _showEligibility(context);
      case RegistrationState.waitlisted:
        label = '候补中 查看';
        action = () => _showRegistration(context);
      case RegistrationState.unknown:
        label = '查看详情';
        filled = false;
        action = onOpenDetail ?? () => _openOfficial(activity.aid);
    }
    final child = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontWeight: FontWeight.w500),
    );
    if (filled) {
      return FilledButton(
        onPressed: action,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(0, 34),
        ),
        child: child,
      );
    }
    return OutlinedButton(
      onPressed: action,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(0, 34),
      ),
      child: child,
    );
  }

  void _openOfficial(String aid) => onOpenOfficial(aid);

  Future<void> _showRegistration(BuildContext context) async {
    RegistrationInfo? info;
    if (!service.isOffline) {
      try {
        info = await service.fetchRegistrationInfo(
          activity.aid,
          activity: activity,
        );
      } catch (_) {
        info = null;
      }
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('报名信息'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(activity.name, style: Theme.of(ctx).textTheme.titleSmall),
            const SizedBox(height: 8),
            Text(
              '状态：${activityRegistrationLabel(info?.state ?? activity.effectiveRegistrationState)}',
            ),
            if (info != null && info.msg.isNotEmpty) Text(info.msg),
            if (info != null && info.remainder != null)
              Text('已报 ${info.registerCount} 人 剩余 ${info.remainder} 个名额'),
            const SizedBox(height: 8),
            Text(formatBeijingRange(activity.startTime, activity.endTime)),
            if (activity.location.isNotEmpty) Text(activity.location),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _openOfficial(activity.aid);
            },
            child: const Text('在学务中心中查看'),
          ),
        ],
      ),
    );
  }

  Future<void> _showEligibility(BuildContext context) async {
    final note = activity.eligibilityNote.isNotEmpty
        ? activity.eligibilityNote
        : '当前账号不满足该活动的报名要求';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('报名要求'),
        content: Text('${activity.name}\n\n$note'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _openOfficial(activity.aid);
            },
            child: const Text('在学务中心中查看'),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.hint,
    this.actions = const <Widget>[],
  });
  final IconData icon;
  final String title;
  final String hint;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 44, color: scheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                title,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w500),
                textAlign: TextAlign.center,
              ),
              if (hint.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  hint,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: actions,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ====================== 我的活动 ======================

class _MineTab extends StatefulWidget {
  const _MineTab({
    required this.controller,
    required this.service,
    required this.gates,
    required this.onOpenOfficial,
    this.onScanQr,
  });
  final ActivityController controller;
  final ActivityService service;
  final Map<String, bool> gates;
  final void Function(String aid) onOpenOfficial;
  final void Function(String aid)? onScanQr;
  @override
  State<_MineTab> createState() => _MineTabState();
}

class _MineTabState extends State<_MineTab> with AutomaticKeepAliveClientMixin {
  int _section = 0;
  @override
  bool get wantKeepAlive => true;

  static const _sections = ['已报名', '候补中', '已完成'];

  bool _signedIn(String aid) {
    for (final m in widget.controller.current.myItems) {
      if (m.aid == aid && m.signedIn) return true;
    }
    return false;
  }

  bool _isPastActivity(SchoolActivity a, DateTime now) {
    final end = a.endTime;
    if (end != null) return end.isBefore(now);
    final start = a.startTime;
    if (start != null) return start.isBefore(now);
    return false;
  }

  List<SchoolActivity> _items(ActivityState state) {
    final now = DateTime.now();
    final sub = state.subscription;
    final reminderSet = {...sub.reminderAids};
    for (final a in state.activities) {
      if (a.reminders.isNotEmpty) reminderSet.add(a.aid);
    }
    final joinedSet = {...sub.joinedAids};
    for (final a in state.activities) {
      if (a.registered) joinedSet.add(a.aid);
    }
    final byAid = <String, SchoolActivity>{};
    for (final a in state.activities) {
      byAid[a.aid] = a;
    }
    bool isEnrolled(SchoolActivity a) =>
        a.isRegistered ||
        joinedSet.contains(a.aid) ||
        _hasUnsignedMine(state, a.aid);
    bool isDone(SchoolActivity a) =>
        a.attended ||
        _signedIn(a.aid) ||
        (isEnrolled(a) && _isPastActivity(a, now));

    List<SchoolActivity> out;
    switch (_section) {
      case 0:
        // 已报名：报名成功但还未去（时间未到、未签到）
        out = [
          for (final a in state.activities)
            if (isEnrolled(a) && !isDone(a)) a,
        ];
        for (final m in state.myItems) {
          if (m.signedIn || byAid.containsKey(m.aid)) continue;
          final item = _fromMyItem(m);
          if (!_isPastActivity(item, now)) out.add(item);
        }
        break;
      case 1:
        // 候补中：点击了候补/余位提醒监听，且尚未报名成功或完成
        out = [
          for (final a in state.activities)
            if (reminderSet.contains(a.aid) && !isEnrolled(a) && !isDone(a)) a,
        ];
        break;
      default:
        // 已完成：已参加/已签到，或已报名且活动时间已过
        out = [
          for (final a in state.activities)
            if (isDone(a)) a,
        ];
        for (final m in state.myItems) {
          if (byAid.containsKey(m.aid)) continue;
          final item = _fromMyItem(m);
          if (m.signedIn || _isPastActivity(item, now)) out.add(item);
        }
        break;
    }
    // 最近/最新的排在最上面：开始时间降序，无时间排后。
    out.sort((a, b) {
      final ta = a.startTime;
      final tb = b.startTime;
      if (ta == null && tb == null) return 0;
      if (ta == null) return 1;
      if (tb == null) return -1;
      return tb.compareTo(ta);
    });
    return out;
  }

  bool _hasUnsignedMine(ActivityState state, String aid) {
    for (final m in state.myItems) {
      if (m.aid == aid && !m.signedIn) return true;
    }
    return false;
  }

  SchoolActivity _fromMyItem(MyActivityItem m) {
    return SchoolActivity(
      aid: m.aid,
      name: m.name,
      posterUrl: m.posterUrl,
      startTime: m.startTime,
      endTime: m.endTime,
      location: m.location,
      category: m.category,
      partakeScore: m.partakeScore,
      registered: !m.signedIn,
      attended: m.signedIn,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller.listenable,
      builder: (context, _) {
        final state = controller.current;
        final items = _items(state);
        final hPad = _activityHorizontalPad(context);
        return CustomScrollView(
          slivers: [
            if ((widget.gates[flag1108ActivityPoints] ?? true) &&
                (widget.gates[FeatureGateService
                        .flag1114PolicyActivityPoints] ??
                    true))
              SliverToBoxAdapter(
                child: _PointsSummary(
                  service: widget.service,
                  onOpenOfficial: widget.onOpenOfficial,
                ),
              ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 4),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < _sections.length; i++)
                        _FilterChipX(
                          label: _sections[i],
                          selected: _section == i,
                          onTap: () => setState(() => _section = i),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (items.isEmpty)
              SliverToBoxAdapter(
                child: _EmptyState(
                  icon: Icons.event_note_rounded,
                  title: _emptyTitle(_section),
                  hint: '',
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 24),
                sliver: SliverList.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) => _MyActivityCard(
                    key: ValueKey('my-activity-${items[index].aid}'),
                    activity: items[index],
                    controller: controller,
                    service: widget.service,
                    signedIn:
                        items[index].attended || _signedIn(items[index].aid),
                    sectionLabel: _sections[_section],
                    sectionIndex: _section,
                    nativeEnrollEnabled: true,
                    onOpenOfficial: widget.onOpenOfficial,
                    onScanQr: widget.onScanQr,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  String _emptyTitle(int section) {
    switch (section) {
      case 0:
        return '暂无已报名活动';
      case 1:
        return '暂无候补中活动';
      default:
        return '暂无已完成活动';
    }
  }
}

class _MyActivityCard extends StatelessWidget {
  const _MyActivityCard({
    super.key,
    required this.activity,
    required this.controller,
    required this.service,
    required this.signedIn,
    required this.sectionLabel,
    required this.sectionIndex,
    required this.nativeEnrollEnabled,
    required this.onOpenOfficial,
    this.onScanQr,
  });
  final SchoolActivity activity;
  final ActivityController controller;
  final ActivityService service;
  final bool signedIn;
  final String sectionLabel;
  final int sectionIndex;
  final bool nativeEnrollEnabled;
  final void Function(String aid) onOpenOfficial;
  final void Function(String aid)? onScanQr;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final time = formatBeijingRange(activity.startTime, activity.endTime);
    final place = joinActivityMeta([activity.campus, activity.location]);
    final meta = joinActivityMeta([
      if (activity.category.isNotEmpty) activity.category,
      if (activity.partakeScore != null)
        '参与分 ${formatActivityScore(activity.partakeScore!)}',
    ]);
    final canCancel =
        activity.isRegistered &&
        nativeEnrollEnabled &&
        service.nativeWritesAvailable;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 56,
                child: AspectRatio(
                  aspectRatio: 5 / 7,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ActivityPoster(activity: activity, borderRadius: 8),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      activity.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 4),
                    if (meta.isNotEmpty)
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    if (time.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(
                            Icons.schedule_rounded,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              time,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (place.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(
                            Icons.place_outlined,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              place,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ActivityStatusChip(
                label: sectionLabel,
                color: switch (sectionIndex) {
                  0 => activityStateColor(
                    context,
                    RegistrationState.registered,
                  ),
                  1 => activityStateColor(
                    context,
                    RegistrationState.waitlisted,
                  ),
                  _ => activityStateColor(context, RegistrationState.available),
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              if (sectionIndex == 2)
                TextButton.icon(
                  key: ValueKey('my-activity-official-${activity.aid}'),
                  onPressed: () => onOpenOfficial(activity.aid),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('查看'),
                )
              else ...[
                TextButton.icon(
                  key: ValueKey('my-activity-official-${activity.aid}'),
                  onPressed: () => onOpenOfficial(activity.aid),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('在学务中心中查看'),
                ),
                TextButton.icon(
                  key: ValueKey('my-activity-calendar-${activity.aid}'),
                  onPressed: () => _exportCalendar(context),
                  icon: const Icon(Icons.event_available_rounded, size: 16),
                  label: const Text('添加到日历'),
                ),
                if (onScanQr != null &&
                    activity.registered &&
                    activity.checkinEligible != false)
                  TextButton.icon(
                    key: ValueKey('my-activity-scan-${activity.aid}'),
                    onPressed: () => onScanQr!(activity.aid),
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
                    label: const Text('扫码签到'),
                  ),
                if (canCancel)
                  TextButton.icon(
                    key: ValueKey('my-activity-cancel-${activity.aid}'),
                    style: TextButton.styleFrom(foregroundColor: scheme.error),
                    onPressed: () => _confirmCancel(context),
                    icon: const Icon(Icons.logout_rounded, size: 16),
                    label: const Text('退报'),
                  ),
                if (activity.isRegistered && !canCancel)
                  TextButton.icon(
                    key: ValueKey(
                      'my-activity-official-cancel-${activity.aid}',
                    ),
                    onPressed: () => onOpenOfficial(activity.aid),
                    icon: const Icon(Icons.logout_rounded, size: 16),
                    label: const Text('在学务中心中退出'),
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  void _snack(BuildContext context, String text) {
    ToastHost().show(text);
  }

  Future<void> _exportCalendar(BuildContext context) async {
    if (service.useDemoData) {
      _snack(context, '演示数据不写入日历文件');
      return;
    }
    final path = await service.exportIcsFile([activity]);
    if (!context.mounted) return;
    _snack(context, path == null ? '无法导出日历文件' : '日程已导出：$path');
  }

  Future<void> _confirmCancel(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认退报？'),
        content: Text('退报 ${activity.name} 后，名额可能被他人取得。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认退报'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final result = await controller.cancel(activity);
    if (!context.mounted) return;
    _snack(context, result.message);
  }
}

// ====================== 活动积分 ======================

class _PointsSummary extends ConsumerStatefulWidget {
  const _PointsSummary({required this.service, required this.onOpenOfficial});
  final ActivityService service;
  final ValueChanged<String> onOpenOfficial;

  @override
  ConsumerState<_PointsSummary> createState() => _PointsSummaryState();
}

class _PointsSummaryState extends ConsumerState<_PointsSummary> {
  ({String account, PolicyScores scores})? _result;
  bool _querying = false;
  bool _autoAttempted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeAutoQuery();
    });
  }

  void _maybeAutoQuery() {
    if (_autoAttempted ||
        widget.service.useDemoData ||
        widget.service.isOffline)
      return;
    final account = PolicyPoints.resolveAccount(
      ref.read(settingsProvider).username,
    );
    if (account.isEmpty || PolicyPoints.cachedFor(account) != null) return;
    _autoAttempted = true;
    unawaited(_query(allowPrompt: false));
  }

  Future<void> _query({required bool allowPrompt}) async {
    if (_querying) return;
    if (widget.service.useDemoData) return;
    if (widget.service.isOffline) {
      if (allowPrompt) ToastHost().show('当前处于离线模式，请连接网络后查询');
      return;
    }
    final account = PolicyPoints.resolveAccount(
      ref.read(settingsProvider).username,
    );
    if (account.isEmpty) {
      if (allowPrompt) ToastHost().show('请先登录 GradeMonitor');
      return;
    }
    setState(() => _querying = true);
    try {
      final scores = await PolicyPoints.shared.query(
        context,
        account,
        allowPrompt: allowPrompt,
      );
      if (mounted &&
          scores != null &&
          PolicyPoints.resolveAccount(ref.read(settingsProvider).username) ==
              account) {
        setState(() => _result = (account: account, scores: scores));
      }
    } catch (_) {
      if (mounted && allowPrompt) {
        ToastHost().show('积分查询失败，请稍后重试');
      }
    } finally {
      if (mounted) setState(() => _querying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = PolicyPoints.resolveAccount(
      ref.watch(settingsProvider).username,
    );
    final PolicyScores? scores;
    if (widget.service.useDemoData) {
      scores = (lecture: 12, seminar: 8);
    } else {
      final local = _result;
      final cached = local?.account == account
          ? local
          : PolicyPoints.cachedFor(account);
      scores = cached?.account == account ? cached?.scores : null;
    }
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final hPad = _activityHorizontalPad(context);
    final noteColor = scheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('活动积分', style: textTheme.titleMedium),
          const SizedBox(height: 10),
          Row(
            key: const ValueKey('activity-points-row'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _StatCard(
                  key: const ValueKey('activity-points-lecture-card'),
                  title: '讲座分',
                  subtitle: '形势与政策讲座',
                  value: scores == null ? '待查询' : '${scores.lecture} 分',
                  icon: Icons.campaign_rounded,
                  width: null,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _StatCard(
                  key: const ValueKey('activity-points-seminar-card'),
                  title: '研讨分',
                  subtitle: '形势与政策研讨',
                  value: scores == null ? '待查询' : '${scores.seminar} 分',
                  icon: Icons.forum_outlined,
                  width: null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '积分可能包含美育讲座，请以学务中心明细为准。',
              key: const ValueKey('activity-points-disclaimer'),
              textAlign: TextAlign.left,
              style: textTheme.bodySmall?.copyWith(
                color: noteColor,
                height: 1.5,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const ValueKey('activity-points-query'),
                onPressed: _querying ? null : () => _query(allowPrompt: true),
                icon: _querying
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('刷新'),
              ),
              OutlinedButton.icon(
                onPressed: () => widget.onOpenOfficial(''),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text('查看'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    super.key,
    required this.title,
    required this.value,
    required this.icon,
    this.subtitle,
    this.width = 170,
  });
  final String title;
  final String value;
  final IconData icon;
  final String? subtitle;
  final double? width;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      width: width,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
