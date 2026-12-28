/// 学业规划合并页：顶部标题 + 圆角分段标签“修读进度”“方案计算”。
///
/// - 整合复用现有 [ProgressPage] 与 [SchemePage] 的 embedded 模式；
/// - 用 [IndexedStack] 切换（两页常驻同一棵树、各持独立 ScrollController），
///   两页的 State（输入、精度、滚动位置、专业选择、方案表单）保持不变；
/// - 修读进度可见性跟随 Flag-1025，预计规划入口跟随 Flag-1112；
/// - 只有一个可用标签时不显示分段栏，直接展示唯一子页；
/// - 跨页导航通过 [academicPlanningTabRequest]（'progress' / 'scheme'）请求切换标签。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/service/feature_gate_service.dart';
import '../../core/service/nav_signal.dart' as nav_signal;
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../widgets/collapsing_top_bar.dart';
import '../../widgets/section_switch.dart';
import '../grades/grades_page.dart';
import '../progress/progress_page.dart';
import '../scheme/scheme_page.dart';

enum AcademicPlanningTab { grades, progress, scheme }

/// 外部（旧 progress/scheme 导航）请求切到某个标签；页面消费后置回 null。
final ValueNotifier<AcademicPlanningTab?> academicPlanningTabRequest =
    ValueNotifier<AcademicPlanningTab?>(null);

/// 把 lead 的字符串 tab 请求（'grades' / 'progress' / 'scheme'）转换成枚举。
AcademicPlanningTab? parseAcademicPlanningTab(String? raw) {
  switch (raw) {
    case 'grades':
      return AcademicPlanningTab.grades;
    case 'progress':
      return AcademicPlanningTab.progress;
    case 'scheme':
      return AcademicPlanningTab.scheme;
  }
  return null;
}

class AcademicPlanningPage extends ConsumerStatefulWidget {
  const AcademicPlanningPage({
    super.key,
    this.initialTab,
    this.showProgress,
    this.showScheme,
  });

  /// 初始标签；为空时默认修读进度（若可见），否则方案计算。
  final AcademicPlanningTab? initialTab;

  /// 可选覆盖：修读进度是否可见；为空时跟随 Flag-1025。
  final bool? showProgress;

  /// 可选覆盖：方案计算是否可见；为空时始终可见。
  final bool? showScheme;

  @override
  ConsumerState<AcademicPlanningPage> createState() =>
      _AcademicPlanningPageState();
}

class _AcademicPlanningPageState extends ConsumerState<AcademicPlanningPage> {
  late AcademicPlanningTab _tab;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab ?? AcademicPlanningTab.grades;
    _attachSignals();
    // 若在本页挂载前已有人写入待处理请求（例如导航初始化），不要丢失。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (nav_signal.academicPlanningTabRequest.value != null) {
        _onRawTabRequest();
      } else if (academicPlanningTabRequest.value != null) {
        _onTypedTabRequest();
      }
    });
  }

  @override
  void didUpdateWidget(covariant AcademicPlanningPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != null &&
        widget.initialTab != oldWidget.initialTab) {
      _tab = widget.initialTab!;
    }
  }

  void _attachSignals() {
    nav_signal.academicPlanningTabRequest.addListener(_onRawTabRequest);
    academicPlanningTabRequest.addListener(_onTypedTabRequest);
  }

  void _detachSignals() {
    nav_signal.academicPlanningTabRequest.removeListener(_onRawTabRequest);
    academicPlanningTabRequest.removeListener(_onTypedTabRequest);
  }

  void _onRawTabRequest() {
    final raw = nav_signal.academicPlanningTabRequest.value;
    if (raw == null) return;
    nav_signal.academicPlanningTabRequest.value = null;
    final tab = parseAcademicPlanningTab(raw);
    if (tab != null) _select(tab);
  }

  void _onTypedTabRequest() {
    final tab = academicPlanningTabRequest.value;
    if (tab == null) return;
    academicPlanningTabRequest.value = null;
    _select(tab);
  }

  void _select(AcademicPlanningTab tab) {
    if (!mounted) return;
    if (_tab != tab) setState(() => _tab = tab);
  }

  @override
  void dispose() {
    _detachSignals();
    super.dispose();
  }

  bool _progressVisible(Map<String, bool> states) {
    final override = widget.showProgress;
    if (override != null) return override;
    return states[FeatureGateService.flag1025Progress] ?? true;
  }

  bool _schemeVisible(Map<String, bool> states) {
    final override = widget.showScheme;
    if (override != null) return override;
    return (states[FeatureGateService.flag1020SchemeChooser] ?? true) ||
        (states[FeatureGateService.flag1021CoreCard] ?? true) ||
        (states[FeatureGateService.flag1022Inputs] ?? true) ||
        (states[FeatureGateService.flag1023Result] ?? true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final compact = isCompactLayout(context);
    final hPad = compact ? 16.0 : 28.0;
    final service = FeatureGateService.instance;
    return ValueListenableBuilder<Map<String, bool>>(
      valueListenable: service.states,
      builder: (context, states, _) {
        final showGrades = compact;
        final showProgress = _progressVisible(states);
        final showScheme = _schemeVisible(states);
        if (!showGrades && !showProgress && !showScheme) {
          return const SizedBox.shrink();
        }
        // 只有一个标签时隐藏分段栏，直接显示唯一子页。
        // 移动端默认首位为「成绩单」，桌面端保持原有「修读进度」「方案计算」不受影响。
        AcademicPlanningTab effective = _tab;
        if (!showGrades && effective == AcademicPlanningTab.grades) {
          effective = showProgress
              ? AcademicPlanningTab.progress
              : AcademicPlanningTab.scheme;
        }
        if (!showProgress && effective == AcademicPlanningTab.progress) {
          effective = showGrades
              ? AcademicPlanningTab.grades
              : AcademicPlanningTab.scheme;
        }
        if (!showScheme && effective == AcademicPlanningTab.scheme) {
          effective = showGrades
              ? AcademicPlanningTab.grades
              : AcademicPlanningTab.progress;
        }

        final visibleCount = (showGrades ? 1 : 0) +
            (showProgress ? 1 : 0) +
            (showScheme ? 1 : 0);
        final showTabs = visibleCount > 1;
        // 只为可见的子页构建 TabPane：被 Flag 关闭的模块不挂载、不发请求；
        // 直接子项带稳定 Key，防止动态开关 Flag 时误销毁另一子页的状态。
        final panes = <Widget>[];
        var activeIndex = 0;
        if (showGrades) {
          if (effective == AcademicPlanningTab.grades) {
            activeIndex = panes.length;
          }
          // 直接挂载原有 GradesPage，保持内部 UI 与滚动行为完全不变。
          panes.add(
            TickerMode(
              key: const ValueKey<String>('academic_grades_pane'),
              enabled: effective == AcademicPlanningTab.grades,
              child: const GradesPage(
                key: PageStorageKey<String>('academic_grades_tab'),
                embedded: true,
              ),
            ),
          );
        }
        if (showProgress) {
          if (effective == AcademicPlanningTab.progress)
            activeIndex = panes.length;
          panes.add(
            TickerMode(
              key: const ValueKey<String>('academic_progress_pane'),
              enabled: effective == AcademicPlanningTab.progress,
              child: const _TabPane(
                key: PageStorageKey<String>('academic_progress_tab'),
                child: ProgressPage(embedded: true),
              ),
            ),
          );
        }
        if (showScheme) {
          if (effective == AcademicPlanningTab.scheme)
            activeIndex = panes.length;
          panes.add(
            TickerMode(
              key: const ValueKey<String>('academic_scheme_pane'),
              enabled: effective == AcademicPlanningTab.scheme,
              child: const _TabPane(
                key: PageStorageKey<String>('academic_scheme_tab'),
                child: SchemePage(embedded: true),
              ),
            ),
          );
        }
        final mobileSections = <({
          AcademicPlanningTab value,
          String label,
          IconData icon,
        })>[
          if (showGrades)
            (
              value: AcademicPlanningTab.grades,
              label: '成绩单',
              icon: Icons.school_rounded,
            ),
          if (showProgress)
            (
              value: AcademicPlanningTab.progress,
              label: '修读进度',
              icon: Icons.donut_large_rounded,
            ),
          if (showScheme)
            (
              value: AcademicPlanningTab.scheme,
              label: '方案计算',
              icon: Icons.calculate_rounded,
            ),
        ];
        final segmentBar = showTabs
            ? Padding(
                padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 8),
                child: SectionSwitch<AcademicPlanningTab>(
                  expand: true,
                  sections: mobileSections,
                  selected: effective,
                  onSelected: _select,
                ),
              )
            : null;

        final stackBody = IndexedStack(
          index: activeIndex,
          sizing: StackFit.expand,
          children: panes,
        );

        if (compact) {
          final topInset = MediaQuery.paddingOf(context).top;
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: NestedScrollView(
              headerSliverBuilder: (context, _) => [
                SliverPersistentHeader(
                  pinned: true,
                  delegate: CollapsingTopBarDelegate(
                    title: '学业发展',
                    topInset: topInset,
                    horizontalPadding: hPad,
                    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                    titleColor: cs.onSurface,
                    expandedHeight: 68,
                    collapsedHeight: 48,
                    expandedFontSize: 26,
                    collapsedFontSize: 18,
                    expandedBottomOffset: 8,
                    trailing: const PlanningActions(),
                    revisionKey: effective,
                  ),
                ),
                if (segmentBar != null)
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: PinnedSegmentBarDelegate(
                      height: 58,
                      backgroundColor: Theme.of(
                        context,
                      ).scaffoldBackgroundColor,
                      revisionKey: effective,
                      child: segmentBar,
                    ),
                  ),
              ],
              body: stackBody,
            ),
          );
        }

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 44, hPad, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '学业发展',
                            style: TextStyle(
                              fontFamily: AppTheme.sansFontFamily,
                              fontSize: 30,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: PlanningActions(),
                            ),
                          ),
                        ],
                      ),
                      if (showTabs) ...[
                        const SizedBox(height: 14),
                        SectionSwitch<AcademicPlanningTab>(
                          expand: true,
                          sections: const [
                            (
                              value: AcademicPlanningTab.progress,
                              label: '修读进度',
                              icon: Icons.donut_large_rounded,
                            ),
                            (
                              value: AcademicPlanningTab.scheme,
                              label: '方案计算',
                              icon: Icons.calculate_rounded,
                            ),
                          ],
                          selected: effective,
                          onSelected: _select,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(child: stackBody),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 圆角分段标签栏：胶囊容器 + 两个分段按钮。
/// 每个子页独立的滚动容器（padding 与独立页一致）；IndexedStack 保活。
/// 每页持有自己的 ScrollController，切换标签后滚动位置不丢失，
/// 也不会与另一页争用 PrimaryScrollController。
class _TabPane extends StatefulWidget {
  const _TabPane({super.key, required this.child});

  final Widget child;

  @override
  State<_TabPane> createState() => _TabPaneState();
}

class _TabPaneState extends State<_TabPane> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final hPad = compact ? 16.0 : 28.0;
    return SingleChildScrollView(
      controller: _controller,
      primary: false,
      padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 32),
      child: widget.child,
    );
  }
}
