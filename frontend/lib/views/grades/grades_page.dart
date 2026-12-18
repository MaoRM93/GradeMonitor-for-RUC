import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/semester_order.dart';
import '../../providers/grades_provider.dart';
import '../../providers/settings_provider.dart';
import '../../widgets/feature_gate.dart';
import '../../widgets/note_banner.dart';
import '../scheme/scheme_core.dart';

class GradesPage extends ConsumerStatefulWidget {
  const GradesPage({super.key});
  @override
  ConsumerState<GradesPage> createState() => _GradesPageState();
}

class _GradesPageState extends ConsumerState<GradesPage> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  String _semester = '全部';
  final Set<String> _calculationSemesters = <String>{};
  int _sortColumnIndex = 0;
  bool _sortAscending = false;

  /// 范围筛选：false = 全部课程；true = 核心绩课程（白名单∩有效成绩）
  bool _scopeCore = false;

  /// 移动端是否切换为完整横向表格视图（默认 false = 适配窄屏的卡片列表）
  bool _mobileTableView = false;

  /// 移动端已展开详情的课程 key 集合
  final Set<String> _expandedCourses = <String>{};

  /// 按学期汇总统计（门数 / 学分 / GPA）
  ///
  /// GPA 口径与表内“绩点”列一致：`jd` 是学分绩点（绩点×学分），
  /// 因此学期 GPA = Σjd ÷ Σxf，与 `GradeCourse.avgGpa` 的单课口径同源。
  ///
  /// **PF 制（两级制）课程不参与 GPA 计算**：既不计入分子 Σjd，
  /// 也不计入分母 Σxf（与教务系统 `sumxf`/`pjxfjd` 口径一致）。
  /// 门数仍按该学期全部课程统计（与下方表格所见门数一致）。
  List<_SemesterStat> _semesterStats(List<GradeCourse> list) {
    final grouped = <String, List<GradeCourse>>{};
    for (final g in list) {
      if (g.xnxq.isEmpty) continue;
      grouped.putIfAbsent(g.xnxq, () => []).add(g);
    }
    final stats = <_SemesterStat>[];
    grouped.forEach((term, courses) {
      var credits = 0.0;
      var jdSum = 0.0;
      var counted = 0;
      var passFail = 0;
      for (final c in courses) {
        // PF 制课程（P/F、合格/不合格…）整体剔除，不参与 GPA 与学分合计
        if (CoreGpaUtil.isPassFail(c)) {
          passFail++;
          continue;
        }
        final xf = double.tryParse(c.xf);
        final jd = double.tryParse(c.jd);
        if (xf == null || xf <= 0 || jd == null) continue;
        credits += xf;
        jdSum += jd;
        counted++;
      }
      stats.add(
        _SemesterStat(
          term: term,
          count: courses.length,
          countedCourses: counted,
          passFailCourses: passFail,
          credits: credits,
          jdSum: jdSum,
          gpa: credits > 0 ? jdSum / credits : null,
        ),
      );
    });
    // 学期降序（新学年在上，同学年：国际小学期 > 春季 > 秋季）
    stats.sort((a, b) => SemesterOrder.compareDesc(a.term, b.term));
    return stats;
  }

  /// 计算任意课程集合的学分加权平均绩点。
  ///
  /// 与学期卡片一致：PF 制课程及缺少有效学分/绩点的课程不参与计算。
  double? _weightedGpa(Iterable<GradeCourse> courses) {
    var credits = 0.0;
    var jdSum = 0.0;
    for (final course in courses) {
      if (CoreGpaUtil.isPassFail(course)) continue;
      final xf = double.tryParse(course.xf);
      final jd = double.tryParse(course.jd);
      if (xf == null || xf <= 0 || jd == null) continue;
      credits += xf;
      jdSum += jd;
    }
    return credits > 0 ? jdSum / credits : null;
  }

  int _numCmp(String a, String b) {
    final na = double.tryParse(a) ?? 0;
    final nb = double.tryParse(b) ?? 0;
    return na.compareTo(nb);
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.read(gradesProvider.notifier).fetchGrades();
      ref.read(rankProvider.notifier).fetchRank();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gradesAsync = ref.watch(gradesProvider);
    final settings = ref.watch(settingsProvider);
    // Flag-1016：隐藏未知课程可被远程静默下线（开关状态叠加设置页开关）
    final hideUnknown =
        settings.hideUnknownCourses &&
        featureEnabled(FeatureGateService.flag1016HideUnknown);
    final colorScheme = Theme.of(context).colorScheme;
    // 与搜索框 OutlineInputBorder 同源的边框色（跟随主题亮暗）
    final borderColor = colorScheme.outline;

    // 学期筛选选项：来自全部成绩数据的学期集合（降序）
    final gradesList = gradesAsync.asData?.value ?? const <GradeCourse>[];
    final semesterSet = <String>{
      for (final g in gradesList)
        if (g.xnxq.isNotEmpty) g.xnxq,
    };
    final semesterItems = <String>[
      '全部',
      ...SemesterOrder.sortDesc(semesterSet),
    ];
    final semesterValue = semesterItems.contains(_semester) ? _semester : '全部';

    // 核心绩口径：白名单 ∩ 有效课程（与下方核心绩筛选所见课程集合一致）
    final coreResult = gradesList.isEmpty
        ? null
        : CoreGpaUtil.analyze(gradesList);
    final coreCount = coreResult?.courses.length ?? 0;
    final coreText = coreResult?.gpaText ?? '-';

    // 按学期统计（已应用“隐藏未知课程”口径，与表格所见一致）
    final statSource = hideUnknown
        ? gradesList.where((g) => g.kcname != '未知课程').toList()
        : gradesList;
    final semesterStats = _semesterStats(statSource);
    final calculationTerms = semesterItems.where((term) => term != '全部');
    final calculationCourses = statSource
        .where((course) => _calculationSemesters.contains(course.xnxq))
        .toList();
    final calculationGpa = _weightedGpa(calculationCourses);
    final calculationCoreGpa = CoreGpaUtil.analyze(calculationCourses).gpa;

    final compact = isCompactLayout(context);
    final hPad = compact ? 16.0 : 28.0;

    final headerWidget = Padding(
      padding: EdgeInsets.fromLTRB(hPad, compact ? 30 : 44, hPad, 12),
      child: Row(
        children: [
          Text(
            '成绩单',
            style: TextStyle(
              fontSize: compact ? 26 : 28,
              fontWeight: FontWeight.w700,
              color: colorScheme.onSurface,
            ),
          ),
          const Spacer(),
          if (compact)
            TextButton.icon(
              onPressed: () =>
                  setState(() => _mobileTableView = !_mobileTableView),
              style: TextButton.styleFrom(
                foregroundColor: colorScheme.primary,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 34),
              ),
              icon: Icon(
                _mobileTableView
                    ? Icons.view_agenda_outlined
                    : Icons.table_chart_outlined,
                size: 17,
              ),
              label: Text(
                _mobileTableView ? '卡片视图' : '表格视图',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
        ],
      ),
    );

    final bannerWidget = Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
      child: NoteBanner.warning(
        persistKey: 'grades_core_gpa',
        title: '注意',
        text:
            '由于学校培养方案持续更新，不同年级、专业的课程类别与培养要求可能存在差异，'
            '且培养方案中的课程分类与教务系统实际记录的字段可能不完全对应，'
            '因此本功能的核心绩筛选及平均学分绩点计算结果可能存在一定误差，仅供参考。'
            '请以学校及学院发布的正式文件和教务系统核算结果为准，'
            '并自行核验相关课程的纳入范围及计算结果。',
      ),
    );

    final toolbarWidget = Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return ValueListenableBuilder<Map<String, bool>>(
            valueListenable: FeatureGateService.instance.states,
            builder: (context, flags, _) {
              bool enabled(String flag) => flags[flag] ?? true;
              const controlHeight = 40.0;
              final labelStyle = TextStyle(
                fontFamily: AppTheme.sansFontFamily,
                fontSize: 14,
                color: colorScheme.onSurface.withValues(alpha: .6),
              );
              final dropdownStyle = TextStyle(
                fontFamily: AppTheme.sansFontFamily,
                fontSize: 13,
                color: colorScheme.onSurface,
              );
              double textWidth(String text, TextStyle style) {
                final painter = TextPainter(
                  text: TextSpan(text: text, style: style),
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                  maxLines: 1,
                )..layout();
                final width = painter.width.ceilToDouble();
                painter.dispose();
                return width;
              }

              final semesterWidth =
                  semesterItems
                      .map((term) => textWidth(term, dropdownStyle))
                      .reduce((a, b) => a > b ? a : b) +
                  42;
              final scopeWidth = textWidth('核心绩课程', dropdownStyle) + 42;
              final coreLabel =
                  '核心课数：$coreCount/${gradesList.length}，核心绩：$coreText';
              final coreStyle = TextStyle(
                fontFamily: AppTheme.sansFontFamily,
                fontSize: compact ? 13 : 14,
                fontWeight: FontWeight.w700,
                color: colorScheme.primary,
              );
              final searchControl = FeatureGate(
                flag: FeatureGateService.flag1010Search,
                fallback: const SizedBox.shrink(),
                child: _filterFrame(
                  key: const ValueKey('grades-search-frame'),
                  height: controlHeight,
                  borderColor: borderColor,
                  child: TextField(
                    controller: _searchController,
                    style: const TextStyle(
                      fontFamily: AppTheme.sansFontFamily,
                      fontSize: 13,
                    ),
                    textAlignVertical: TextAlignVertical.center,
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 0,
                      ),
                      hintText: '搜索课程名称...',
                      hintStyle: const TextStyle(
                        fontFamily: AppTheme.sansFontFamily,
                        fontSize: 12,
                      ),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        size: 16,
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              icon: const Icon(
                                Icons.clear_rounded,
                                size: 16,
                              ),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                      suffixIconConstraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                    ),
                    onChanged: (value) =>
                        setState(() => _searchQuery = value),
                  ),
                ),
              );

              if (compact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (enabled(FeatureGateService.flag1010Search)) ...[
                      searchControl,
                      const SizedBox(height: 8),
                    ],
                    if (enabled(FeatureGateService.flag1011SemesterFilter) ||
                        enabled(FeatureGateService.flag1012CoreRange))
                      Row(
                        children: [
                          if (enabled(
                            FeatureGateService.flag1011SemesterFilter,
                          ))
                            Expanded(
                              flex: 3,
                              child: _filterFrame(
                                key: const ValueKey('grades-semester-frame'),
                                height: controlHeight,
                                borderColor: borderColor,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  child: DropdownButton<String>(
                                    value: semesterValue,
                                    style: dropdownStyle,
                                    dropdownColor: AppShape.overlayFill(
                                      colorScheme,
                                    ),
                                    elevation: 8,
                                    borderRadius: AppShape.inner,
                                    menuMaxHeight: 300,
                                    isExpanded: true,
                                    underline: const SizedBox(),
                                    isDense: true,
                                    items: semesterItems
                                        .map(
                                          (term) => DropdownMenuItem(
                                            value: term,
                                            child: Text(
                                              term == '全部' ? '全部学期' : term,
                                              style: dropdownStyle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        )
                                        .toList(),
                                    onChanged: (value) => setState(
                                      () => _semester = value ?? '全部',
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (enabled(
                                FeatureGateService.flag1011SemesterFilter,
                              ) &&
                              enabled(FeatureGateService.flag1012CoreRange))
                            const SizedBox(width: 8),
                          if (enabled(FeatureGateService.flag1012CoreRange))
                            Expanded(
                              flex: 2,
                              child: _filterFrame(
                                key: const ValueKey('grades-scope-frame'),
                                height: controlHeight,
                                borderColor: borderColor,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  child: DropdownButton<String>(
                                    value: _scopeCore ? 'core' : 'all',
                                    style: dropdownStyle,
                                    dropdownColor: AppShape.overlayFill(
                                      colorScheme,
                                    ),
                                    elevation: 8,
                                    borderRadius: AppShape.inner,
                                    menuMaxHeight: 300,
                                    isExpanded: true,
                                    underline: const SizedBox(),
                                    isDense: true,
                                    items: [
                                      DropdownMenuItem(
                                        value: 'all',
                                        child: Text(
                                          '全部课程',
                                          style: dropdownStyle,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: 'core',
                                        child: Text(
                                          '核心绩课程',
                                          style: dropdownStyle,
                                        ),
                                      ),
                                    ],
                                    onChanged: (value) => setState(
                                      () => _scopeCore = value == 'core',
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    if (enabled(FeatureGateService.flag1013CoreBadge) ||
                        enabled(FeatureGateService.flag1015Sort)) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (enabled(FeatureGateService.flag1013CoreBadge))
                            Expanded(
                              child: Text(
                                coreLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: coreStyle,
                              ),
                            ),
                          if (enabled(FeatureGateService.flag1015Sort) &&
                              !_mobileTableView)
                            _buildMobileSortChip(colorScheme),
                        ],
                      ),
                    ],
                  ],
                );
              }

              final semesterControl = FeatureGate(
                flag: FeatureGateService.flag1011SemesterFilter,
                fallback: const SizedBox.shrink(),
                child: _filterControl(
                  label: '学期：',
                  frameKey: const ValueKey('grades-semester-frame'),
                  labelStyle: labelStyle,
                  width: semesterWidth,
                  height: controlHeight,
                  borderColor: borderColor,
                  child: DropdownButton<String>(
                    value: semesterValue,
                    style: dropdownStyle,
                    dropdownColor: AppShape.overlayFill(colorScheme),
                    elevation: 8,
                    borderRadius: AppShape.inner,
                    menuMaxHeight: 300,
                    isExpanded: true,
                    alignment: AlignmentDirectional.centerStart,
                    items: semesterItems
                        .map(
                          (term) => DropdownMenuItem(
                            value: term,
                            child: Text(
                              term,
                              style: dropdownStyle,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) =>
                        setState(() => _semester = value ?? '全部'),
                    underline: const SizedBox(),
                    isDense: true,
                  ),
                ),
              );
              final scopeControl = FeatureGate(
                flag: FeatureGateService.flag1012CoreRange,
                fallback: const SizedBox.shrink(),
                child: _filterControl(
                  label: '范围：',
                  frameKey: const ValueKey('grades-scope-frame'),
                  labelStyle: labelStyle,
                  width: scopeWidth,
                  height: controlHeight,
                  borderColor: borderColor,
                  child: DropdownButton<String>(
                    value: _scopeCore ? 'core' : 'all',
                    style: dropdownStyle,
                    dropdownColor: AppShape.overlayFill(colorScheme),
                    elevation: 8,
                    borderRadius: AppShape.inner,
                    menuMaxHeight: 300,
                    isExpanded: true,
                    alignment: AlignmentDirectional.centerStart,
                    items: [
                      DropdownMenuItem(
                        value: 'all',
                        child: Text('全部课程', style: dropdownStyle),
                      ),
                      DropdownMenuItem(
                        value: 'core',
                        child: Text('核心绩课程', style: dropdownStyle),
                      ),
                    ],
                    onChanged: (value) =>
                        setState(() => _scopeCore = value == 'core'),
                    underline: const SizedBox(),
                    isDense: true,
                  ),
                ),
              );
              final coreBadge = FeatureGate(
                flag: FeatureGateService.flag1013CoreBadge,
                fallback: const SizedBox.shrink(),
                child: Tooltip(
                  message:
                      '核心绩＝核心绩课程白名单（按 kclbname 全字匹配）的学分加权平均绩点（Σ绩点÷Σ学分）。统计课程集合与“核心绩课程”筛选所见完全一致。',
                  child: SizedBox(
                    height: controlHeight,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        coreLabel,
                        maxLines: 1,
                        style: coreStyle,
                      ),
                    ),
                  ),
                ),
              );

              final controls = <Widget>[
                if (enabled(FeatureGateService.flag1010Search))
                  Expanded(child: searchControl),
                if (enabled(FeatureGateService.flag1011SemesterFilter))
                  semesterControl,
                if (enabled(FeatureGateService.flag1012CoreRange)) scopeControl,
                if (enabled(FeatureGateService.flag1013CoreBadge)) coreBadge,
              ];
              final minWidth =
                  (enabled(FeatureGateService.flag1010Search) ? 88.0 : 0) +
                  (enabled(FeatureGateService.flag1011SemesterFilter)
                      ? semesterWidth + textWidth('学期：', labelStyle) + 6
                      : 0) +
                  (enabled(FeatureGateService.flag1012CoreRange)
                      ? scopeWidth + textWidth('范围：', labelStyle) + 6
                      : 0) +
                  (enabled(FeatureGateService.flag1013CoreBadge)
                      ? textWidth(coreLabel, coreStyle)
                      : 0) +
                  (controls.isEmpty ? 0 : (controls.length - 1) * 6);
              final width = constraints.maxWidth;
              Widget row(double rowWidth) => SizedBox(
                width: rowWidth,
                height: controls.isEmpty ? 0 : controlHeight,
                child: Row(spacing: 6, children: controls),
              );
              return width >= minWidth
                  ? row(width)
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: row(minWidth.toDouble()),
                    );
            },
          );
        },
      ),
    );

    final statsWidget = semesterStats.isNotEmpty
        ? FeatureGate(
            flag: FeatureGateService.flag1014SemesterStats,
            child: Column(
              children: [
                _buildExtractionCalculator(
                  colorScheme: colorScheme,
                  borderColor: borderColor,
                  terms: calculationTerms.toList(),
                  averageGpa: calculationGpa,
                  coreAverageGpa: calculationCoreGpa,
                  compact: compact,
                ),
                _buildSemesterStats(
                  colorScheme,
                  semesterStats,
                  compact: compact,
                ),
              ],
            ),
          )
        : const SizedBox.shrink();

    // 成绩单顶端紧凑概览：GPA / 班级排名 / 专业排名 / 修读课程。
    // 查询次数已移入仪表板监控详情；全局指标与学期/核心绩筛选分区展示。
    final rankData = ref.watch(rankProvider).asData?.value;
    final compactHeaderWidget = Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, compact ? 8 : 12),
      child: _buildQuickOverview(rankData, compact: compact),
    );

    List<GradeCourse> filterAndSort(List<GradeCourse> grades) {
      final list = hideUnknown
          ? grades.where((g) => g.kcname != '未知课程').toList()
          : grades;
      final bySemester = _semester == '全部'
          ? list
          : list.where((g) => g.xnxq == _semester).toList();
      final inScope = _scopeCore
          ? bySemester
                .where(
                  (g) => (coreResult?.courses ?? const <GradeCourse>[])
                      .contains(g),
                )
                .toList()
          : bySemester;
      final filtered = _searchQuery.isEmpty
          ? inScope
          : inScope
                .where(
                  (g) => g.kcname.toLowerCase().contains(
                    _searchQuery.toLowerCase(),
                  ),
                )
                .toList();
      final sorted = List<GradeCourse>.from(filtered);
      sorted.sort((a, b) {
        int cmp;
        switch (_sortColumnIndex) {
          case 0:
            cmp = SemesterOrder.compareAsc(a.xnxq, b.xnxq);
            break;
          case 1:
            cmp = a.kcname.compareTo(b.kcname);
            break;
          case 2:
            cmp = _numCmp(a.xf, b.xf);
            break;
          case 3:
            cmp = _numCmp(a.cjxm1, b.cjxm1);
            break;
          case 4:
            cmp = _numCmp(a.cjxm3, b.cjxm3);
            break;
          case 5:
            cmp = _numCmp(a.zcj, b.zcj);
            break;
          case 6:
            cmp = _numCmp(a.jd, b.jd);
            break;
          case 7:
            cmp = _numCmp(a.avgGpa, b.avgGpa);
            break;
          default:
            cmp = 0;
        }
        return _sortAscending ? cmp : -cmp;
      });
      return sorted;
    }

    String emptyMessage() => _searchQuery.isNotEmpty
        ? '无匹配结果'
        : _scopeCore
        ? '核心绩课程在当前筛选下暂无有效成绩'
        : _semester != '全部'
        ? '该学期暂无成绩数据'
        : '暂无成绩数据';

    // 移动端：整页采用 CustomScrollView 统一上下滚动，避免顶部提示/筛选/统计把成绩列表挤成窄缝。
    if (compact) {
      return Scaffold(
        body: SafeArea(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: headerWidget),
              SliverToBoxAdapter(child: compactHeaderWidget),
              SliverToBoxAdapter(child: bannerWidget),
              SliverToBoxAdapter(child: toolbarWidget),
              if (semesterStats.isNotEmpty)
                SliverToBoxAdapter(child: statsWidget),
              ...gradesAsync.when(
                data: (grades) {
                  final sorted = filterAndSort(grades);
                  if (sorted.isEmpty) {
                    return [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 48),
                            child: Text(
                              emptyMessage(),
                              style: TextStyle(
                                color: colorScheme.onSurface.withValues(
                                  alpha: .35,
                                ),
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ];
                  }
                  if (!_mobileTableView) {
                    return [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 24),
                        sliver: SliverList.separated(
                          itemCount: sorted.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: AppShape.gapInner),
                          itemBuilder: (context, index) => _buildMobileGradeRow(
                            sorted[index],
                            colorScheme,
                            index: index,
                            total: sorted.length,
                          ),
                        ),
                      ),
                    ];
                  }
                  return [
                    SliverToBoxAdapter(
                      child: _buildMobileScrollableTable(
                        sorted,
                        colorScheme,
                        hPad: hPad,
                      ),
                    ),
                  ];
                },
                loading: () => const [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(child: CircularProgressIndicator()),
                  ),
                ],
                error: (_, _) => [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        '加载成绩失败',
                        style: TextStyle(
                          color: colorScheme.error,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    // 桌面端：保持原有冻结表头 + 数据区独立垂直滚动布局。
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            headerWidget,
            compactHeaderWidget,
            bannerWidget,
            toolbarWidget,
            if (semesterStats.isNotEmpty) statsWidget,
            Expanded(
              child: gradesAsync.when(
                data: (grades) {
                  final sorted = filterAndSort(grades);
                  if (sorted.isEmpty) {
                    return Center(
                      child: Text(
                        emptyMessage(),
                        style: TextStyle(
                          color: colorScheme.onSurface.withValues(alpha: .35),
                          fontSize: 14,
                        ),
                      ),
                    );
                  }

                  // 冻结表头：表头表固定，数据表单独垂直滚动（表头不随滚动移动）；
                  // 两表共用同一组列宽（按可用宽度自适应），保证表头与数据列对齐。
                  // 外边距 28 与上方警告条、学期统计卡一致，随窗口宽度自适应。
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      final available = constraints.maxWidth - hPad * 2 - 2;
                      final widths = _adaptiveWidths(available);
                      final tableWidth =
                          widths.fold<double>(0, (a, b) => a + b) +
                          _tableChrome;
                      final contentWidth = tableWidth < available
                          ? available
                          : tableWidth;
                      return Container(
                        margin: EdgeInsets.fromLTRB(hPad, 4, hPad, 14),
                        clipBehavior: Clip.antiAlias,
                        // 表格底色：浅色模式为纯白（cs.surface 即 0xFFFFFFFF），
                        // 深色模式自动跟随主题深色 surface，无需写死白色。
                        decoration: BoxDecoration(
                          color: colorScheme.surface,
                          borderRadius: AppShape.outer,
                        ),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: contentWidth,
                            // DataTable 本体不自带底色，用 ColoredBox 铺满 surface：
                            // 浅色下即纯白，深色下为深色 surface，跟随主题。
                            child: ColoredBox(
                              color: colorScheme.surface,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // 表头（固定，不随数据滚动）
                                  DataTable(
                                    sortColumnIndex: _sortColumnIndex,
                                    sortAscending: _sortAscending,
                                    // 表头底色比数据区更深一档（主色淡淡叠在灰底上）
                                    headingRowColor: WidgetStateProperty.all(
                                      Color.alphaBlend(
                                        colorScheme.primary.withValues(
                                          alpha: .12,
                                        ),
                                        colorScheme.surfaceContainerHighest,
                                      ),
                                    ),
                                    headingTextStyle: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.onSurface,
                                    ),
                                    columnSpacing: 8,
                                    horizontalMargin: 8,
                                    columns: _headColumnsFor(widths),
                                    rows: const [],
                                  ),
                                  // 数据区（仅该区域垂直滚动，表头恒定在上方）
                                  Expanded(
                                    child: SingleChildScrollView(
                                      child: DataTable(
                                        headingRowHeight: 0,
                                        dataRowColor: WidgetStatePropertyAll(
                                          colorScheme.surface,
                                        ),
                                        dataTextStyle: TextStyle(
                                          fontSize: 12,
                                          color: colorScheme.onSurface,
                                        ),
                                        columnSpacing: 8,
                                        horizontalMargin: 8,
                                        columns: _bodyColumnsFor(widths),
                                        rows: sorted
                                            .map(
                                              (course) =>
                                                  _dataRow(course, colorScheme),
                                            )
                                            .toList(),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => Center(
                  child: Text(
                    '加载成绩失败',
                    style: TextStyle(color: colorScheme.error, fontSize: 14),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterControl({
    required String label,
    required Key frameKey,
    required TextStyle labelStyle,
    required double width,
    required double height,
    required Color borderColor,
    required Widget child,
  }) {
    return SizedBox(
      height: height,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(label, style: labelStyle),
          const SizedBox(width: 6),
          SizedBox(
            width: width,
            child: _filterFrame(
              key: frameKey,
              height: height,
              borderColor: borderColor,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: child,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterFrame({
    required Key key,
    required double height,
    required Color borderColor,
    required Widget child,
  }) {
    return Container(
      key: key,
      height: height,
      alignment: Alignment.center,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        // 输入框是页面上的凹槽：用比组底色更深一阶的色差表示，不用描边。
        color: AppShape.insetFill(Theme.of(context).colorScheme),
        borderRadius: AppShape.inner,
      ),
      child: child,
    );
  }

  // ---------- 成绩表：冻结表头（表头表 + 数据表共用列宽） ----------

  void _handleSort(int i, bool asc) {
    setState(() {
      _sortColumnIndex = i;
      _sortAscending = asc;
    });
  }

  Widget _buildMobileSortChip(ColorScheme cs) {
    const labels = <int, String>{
      0: '按学期',
      1: '按课程',
      2: '按学分',
      5: '按加权',
      7: '按绩点',
    };
    final currentLabel = labels[_sortColumnIndex] ?? '按学期';
    return PopupMenuButton<int>(
      tooltip: '排序方式',
      clipBehavior: Clip.antiAlias,
      borderRadius: AppShape.inner,
      onSelected: (col) {
        if (col == _sortColumnIndex) {
          _handleSort(col, !_sortAscending);
        } else {
          _handleSort(col, col == 1);
        }
      },
      itemBuilder: (_) => [
        for (final entry in labels.entries)
          PopupMenuItem<int>(
            value: entry.key,
            child: Row(
              children: [
                Text(entry.value, style: const TextStyle(fontSize: 13)),
                const Spacer(),
                if (_sortColumnIndex == entry.key)
                  Icon(
                    _sortAscending
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded,
                    size: 16,
                    color: cs.primary,
                  ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: AppShape.insetFill(cs),
          borderRadius: AppShape.inner,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _sortAscending
                  ? Icons.arrow_upward_rounded
                  : Icons.arrow_downward_rounded,
              size: 14,
              color: cs.primary,
            ),
            const SizedBox(width: 4),
            Text(
              currentLabel,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withValues(alpha: .78),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 移动端单项成绩卡：严格采用分段式圆角（首尾 20px、中间 8px、缝隙 2px），
  /// 嵌入整页 CustomScrollView 的 SliverList 中，点击展开单科详情。
  Widget _buildMobileGradeRow(
    GradeCourse c,
    ColorScheme cs, {
    required int index,
    required int total,
  }) {
    final key = '${c.kth}_${c.xnxq}_$index';
    final expanded = _expandedCourses.contains(key);
    final radius = AppShape.segmented(first: index == 0, last: index == total - 1);
    return Material(
      color: cs.surface,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: radius,
        onTap: () => setState(() {
          if (!_expandedCourses.remove(key)) {
            _expandedCourses.add(key);
          }
        }),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.kcname,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${c.xnxq.isEmpty ? '-' : c.xnxq}  ${c.xf.isEmpty ? '-' : c.xf} 学分',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurface.withValues(alpha: .52),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Builder(
                        builder: (context) {
                          final gpaText = _gpaDisplay(c);
                          return Text(
                            gpaText,
                            style: _gpaStyle(gpaText, cs).copyWith(
                              fontSize: 17,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '加权 ${c.zcj.isEmpty ? '-' : c.zcj}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurface.withValues(alpha: .55),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                    color: cs.onSurface.withValues(alpha: .38),
                  ),
                ],
              ),
              if (expanded) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppShape.insetFill(cs),
                    borderRadius: AppShape.inner,
                  ),
                  child: Wrap(
                    spacing: 16,
                    runSpacing: 8,
                    children: [
                      _detailPill(cs, '平时成绩', c.cjxm1),
                      _detailPill(cs, '期末成绩', c.cjxm3),
                      _detailPill(cs, '加权成绩', c.zcj),
                      _detailPill(cs, '学分', c.xf),
                      _detailPill(cs, '学分绩点', c.jd),
                      if (c.kclbname.trim().isNotEmpty)
                        _detailPill(cs, '课程类别', c.kclbname),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 移动端表格视图：纵向随整页 CustomScrollView 滚动，横向独立滑动查看全部 8 列。
  Widget _buildMobileScrollableTable(
    List<GradeCourse> sorted,
    ColorScheme colorScheme, {
    required double hPad,
  }) {
    final widths = List<double>.from(_minWidths);
    final contentWidth = widths.fold<double>(0, (a, b) => a + b) + _tableChrome;
    return Container(
      margin: EdgeInsets.fromLTRB(hPad, 4, hPad, 24),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: AppShape.outer,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: contentWidth,
          child: ColoredBox(
            color: colorScheme.surface,
            child: DataTable(
              sortColumnIndex: _sortColumnIndex,
              sortAscending: _sortAscending,
              headingRowColor: WidgetStateProperty.all(
                Color.alphaBlend(
                  colorScheme.primary.withValues(alpha: .12),
                  colorScheme.surfaceContainerHighest,
                ),
              ),
              headingTextStyle: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: colorScheme.onSurface,
              ),
              dataRowColor: WidgetStatePropertyAll(colorScheme.surface),
              dataTextStyle: TextStyle(
                fontSize: 12,
                color: colorScheme.onSurface,
              ),
              columnSpacing: 8,
              horizontalMargin: 8,
              columns: _headColumnsFor(widths),
              rows: sorted
                  .map((course) => _dataRow(course, colorScheme))
                  .toList(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _detailPill(ColorScheme cs, String label, String value) {
    final v = value.trim().isEmpty ? '-' : value.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: cs.onSurface.withValues(alpha: .5),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          v,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
      ],
    );
  }

  Widget _buildExtractionCalculator({
    required ColorScheme colorScheme,
    required Color borderColor,
    required List<String> terms,
    required double? averageGpa,
    required double? coreAverageGpa,
    bool compact = false,
  }) {
    final gpaText = averageGpa?.toStringAsFixed(2) ?? '-';
    final coreGpaText = coreAverageGpa?.toStringAsFixed(2) ?? '-';
    final hPad = compact ? 16.0 : 28.0;
    if (compact) {
      return Padding(
        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: colorScheme.surface,
            borderRadius: AppShape.outer,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '抽取计算',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '选中学期均绩：$gpaText',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: colorScheme.onSurface.withValues(alpha: .72),
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '核心课均绩：$coreGpaText',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: colorScheme.onSurface.withValues(alpha: .72),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: () => _showCalculationSemesterDialog(terms),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  side: BorderSide(color: borderColor),
                  shape: const StadiumBorder(),
                ),
                icon: const Icon(Icons.calendar_month_outlined, size: 15),
                label: Text(
                  _calculationSemesters.isEmpty
                      ? '选择学期'
                      : '已选 ${_calculationSemesters.length} 学期',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 10),
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          // 与紧随其后的学期统计卡共用同一层表面，避免抽取栏显得更灰一阶。
          color: colorScheme.surface,
          borderRadius: AppShape.inner,
        ),
        child: Row(
          children: [
            Text(
              '抽取计算',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: colorScheme.onSurface,
              ),
            ),
            const SizedBox(width: 14),
            OutlinedButton.icon(
              onPressed: () => _showCalculationSemesterDialog(terms),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                side: BorderSide(color: borderColor),
                shape: const RoundedRectangleBorder(
                  borderRadius: AppShape.inner,
                ),
              ),
              icon: const Icon(Icons.calendar_month_outlined, size: 16),
              label: const Text('选择学期', style: TextStyle(fontSize: 13)),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: FittedBox(
                // 计算结果贴在行尾，与左侧的操作入口形成两端对齐
                alignment: Alignment.centerRight,
                fit: BoxFit.scaleDown,
                child: Text(
                  '选中学期平均绩点：$gpaText；核心课平均绩点：$coreGpaText',
                  style: TextStyle(
                    fontSize: 13,
                    color: colorScheme.onSurface.withValues(alpha: .7),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showCalculationSemesterDialog(List<String> terms) async {
    final pending = Set<String>.of(_calculationSemesters);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final scheme = Theme.of(context).colorScheme;
          return AlertDialog(
            backgroundColor: scheme.surfaceContainerHighest,
            surfaceTintColor: Colors.transparent,
            title: Text(
              '选择学期',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: scheme.onSurface,
              ),
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 420),
              child: SizedBox(
                width: double.maxFinite,
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: terms.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 2),
                  itemBuilder: (context, index) {
                    final term = terms[index];
                    final selected = pending.contains(term);
                    return Material(
                      color: selected
                          ? scheme.primary.withValues(alpha: .14)
                          : scheme.surface,
                      borderRadius: AppShape.inner,
                      clipBehavior: Clip.antiAlias,
                      child: CheckboxListTile(
                        value: selected,
                        shape: const RoundedRectangleBorder(
                          borderRadius: AppShape.inner,
                        ),
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                        ),
                        title: Text(
                          term,
                          style: const TextStyle(
                            fontFamily: AppTheme.sansFontFamily,
                            fontSize: 13,
                          ),
                        ),
                        onChanged: (checked) => setDialogState(() {
                          if (checked ?? false) {
                            pending.add(term);
                          } else {
                            pending.remove(term);
                          }
                        }),
                      ),
                    );
                  },
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  setState(() {
                    _calculationSemesters
                      ..clear()
                      ..addAll(pending);
                  });
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('确认'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 学期统计卡片：每个学期一张等宽卡片，显示门数 / 学分 / GPA
  ///
  /// 只呈现各学期结果，不再显示算法说明、合计概览与 PF 门数；
  /// 数据口径仍完全来自 [_semesterStats]（PF 制课程不计入学分与 GPA）。
  Widget _buildSemesterStats(
    ColorScheme colorScheme,
    List<_SemesterStat> stats, {
    bool compact = false,
  }) {
    if (compact) {
      return SizedBox(
        height: 70,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          itemCount: stats.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, index) => SizedBox(
            width: 176,
            child: _semesterCard(colorScheme, stats[index]),
          ),
        ),
      );
    }
    return Padding(
      // 左右边距 28 与下方成绩表格完全一致，卡片行左右边界与表格对齐
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 每行放几张：卡片最小宽度 150，其余按可用宽度均分，
          // 从而每行都铺满 28…宽度-28，且同一行卡片尺寸一致。
          const gap = 8.0;
          const minCardWidth = 150.0;
          final available = constraints.maxWidth;
          var perRow = ((available + gap) / (minCardWidth + gap)).floor().clamp(
            1,
            8,
          );
          if (perRow > stats.length) perRow = stats.length;
          if (perRow < 1) perRow = 1;
          final cardWidth = (available - gap * (perRow - 1)) / perRow;
          final rows = <Widget>[];
          for (var i = 0; i < stats.length; i += perRow) {
            final chunk = stats.sublist(
              i,
              (i + perRow) > stats.length ? stats.length : i + perRow,
            );
            rows.add(
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : gap),
                child: Row(
                  children: [
                    for (var j = 0; j < chunk.length; j++) ...[
                      if (j > 0) const SizedBox(width: gap),
                      SizedBox(
                        width: cardWidth,
                        height: 62,
                        child: _semesterCard(colorScheme, chunk[j]),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: rows,
          );
        },
      ),
    );
  }

  /// 学期统计卡
  ///
  /// 这一组横向卡片是并列的独立模块，不是拼合的整体，因此每张卡都用
  /// 标准圆角（[AppShape.outer]），不做"只有外侧四角大圆角"的分段处理。
  Widget _semesterCard(ColorScheme colorScheme, _SemesterStat s) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        borderRadius: AppShape.outer,
        color: colorScheme.surface,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            s.term,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 5),
          // 保持为一行纯文字，避免图标挤占学期摘要的有效空间。
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              '${s.count}门，${s.credits.toStringAsFixed(1)}学分，绩点：${s.gpa == null ? '-' : s.gpa!.toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: colorScheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  DataColumn _headCol(
    String label, {
    TableColumnWidth? width,
    bool numeric = false,
  }) {
    return DataColumn(
      label: Center(child: Text(label)),
      numeric: numeric,
      headingRowAlignment: MainAxisAlignment.center,
      columnWidth: width,
      // Flag-1015：表头排序可被远程静默下线（null 即整列不可排序）
      onSort: featureEnabled(FeatureGateService.flag1015Sort)
          ? _handleSort
          : null,
    );
  }

  /// 各列固有宽度（表头 label + 排序箭头 + 内边距计算所得）
  static const List<double> _naturalWidths = [
    150, // 学期
    200, // 课程名称
    72, // 学分
    96, // 平时成绩
    96, // 期末成绩
    96, // 加权成绩
    72, // 绩点
    124, // 平均学分绩点
  ];

  /// 各列最小宽度。
  ///
  /// 除“课程名称”外，其余列的固有宽度就是其**内容不可再压缩的下限**（表头文字
  /// 含排序箭头 + 单元格内边距）。低于该值 Flutter 会抛 RenderFlex overflow
  /// （界面出现黄黑警示条），因此压缩只允许发生在“课程名称”这一列；
  /// 窗口再窄则退回本组宽度，由外层横向滚动兜底。
  static const List<double> _minWidths = [
    150, // 学期
    120, // 课程名称（唯一可压缩列）
    72, // 学分
    96, // 平时成绩
    96, // 期末成绩
    96, // 加权成绩
    72, // 绩点
    124, // 平均学分绩点
  ];

  /// DataTable 的额外开销。
  ///
  /// 注意：`columnSpacing` / `horizontalMargin` 只决定单元格**内边距**，而内边距
  /// 是画在 `FixedColumnWidth` 的列宽**内部**的（见 flutter/lib/src/material/
  /// data_table.dart 的 `_buildDataCell`：padding 由 cell 自己消费）。
  /// 因此表格的总宽度 == Σ列宽，不需要再额外加间距与外边距——否则表格会比
  /// 上方统计卡窄掉 72px，这正是"表格宽度没修好"的真实原因。
  static const double _tableChrome = 0;

  /// 按可用宽度自适应列宽，保证表格**始终精确铺满**可用宽度：
  /// - 空间富余：多出来的宽度全部给“课程名称”列；
  /// - 空间不足：先把“课程名称”压到最小，再按各列可压缩比例等比压缩其余列；
  /// - 极端窄窗口（连最小宽度都放不下）：退回最小宽度，由外层横向滚动兜底。
  ///
  /// 表头表与数据表必须使用同一组宽度，否则两表列会错位。
  List<double> _adaptiveWidths(double availableWidth) {
    final target = availableWidth - _tableChrome;
    final natural = _naturalWidths.fold<double>(0, (a, b) => a + b);
    final minSum = _minWidths.fold<double>(0, (a, b) => a + b);
    final widths = List<double>.from(_naturalWidths);

    if (target >= natural) {
      // 富余：全部给课程名称列
      widths[1] += target - natural;
      return widths;
    }
    if (target <= minSum) {
      // 过窄：退回最小宽度，外层横向滚动
      return List<double>.from(_minWidths);
    }

    // 压缩：先压课程名称，再按可压缩比例压其余列
    var deficit = natural - target;
    final courseShrink = (widths[1] - _minWidths[1]).clamp(0.0, deficit);
    widths[1] -= courseShrink;
    deficit -= courseShrink;
    if (deficit > 0) {
      const flexible = [0, 2, 3, 4, 5, 6, 7];
      final spare = flexible.fold<double>(
        0,
        (a, i) => a + (widths[i] - _minWidths[i]),
      );
      if (spare > 0) {
        final ratio = deficit / spare;
        for (final i in flexible) {
          widths[i] -= (widths[i] - _minWidths[i]) * ratio;
        }
      }
    }
    return widths;
  }

  List<DataColumn> _headColumnsFor(List<double> widths) => [
    _headCol('学期', width: FixedColumnWidth(widths[0])),
    _headCol('课程名称', width: FixedColumnWidth(widths[1])),
    _headCol('学分', width: FixedColumnWidth(widths[2]), numeric: true),
    _headCol('平时成绩', width: FixedColumnWidth(widths[3]), numeric: true),
    _headCol('期末成绩', width: FixedColumnWidth(widths[4]), numeric: true),
    _headCol('加权成绩', width: FixedColumnWidth(widths[5]), numeric: true),
    _headCol('绩点', width: FixedColumnWidth(widths[6]), numeric: true),
    _headCol('平均学分绩点', width: FixedColumnWidth(widths[7]), numeric: true),
  ];

  /// 数据表列：隐形表头（空 label、不可排序、0 高），仅用于与表头共用列宽
  List<DataColumn> _bodyColumnsFor(List<double> widths) => [
    for (final w in widths)
      DataColumn(
        label: const SizedBox.shrink(),
        columnWidth: FixedColumnWidth(w),
      ),
  ];

  /// 学期文本：在“学年”后插入换行，两行居中显示（如 2024-2025学年 / 春季学期）
  String _termText(String xnxq) {
    if (xnxq.isEmpty) return '-';
    final i = xnxq.indexOf('学年');
    if (i < 0) return xnxq;
    final rest = xnxq.substring(i + 2);
    return rest.isEmpty ? xnxq : '${xnxq.substring(0, i + 2)}\n$rest';
  }

  DataRow _dataRow(GradeCourse course, ColorScheme cs) {
    return DataRow(
      cells: [
        DataCell(
          Center(
            child: Text(_termText(course.xnxq), textAlign: TextAlign.center),
          ),
        ),
        DataCell(
          Center(
            child: Text(
              course.kcname,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        DataCell(Center(child: Text(course.xf.isEmpty ? '-' : course.xf))),
        DataCell(
          Center(child: Text(course.cjxm1.isEmpty ? '-' : course.cjxm1)),
        ),
        DataCell(
          Center(child: Text(course.cjxm3.isEmpty ? '-' : course.cjxm3)),
        ),
        DataCell(Center(child: Text(course.zcj.isEmpty ? '-' : course.zcj))),
        DataCell(Center(child: Text(course.jd.isEmpty ? '-' : course.jd))),
        DataCell(
          Center(
            child: Builder(
              builder: (context) {
                final gpaText = _gpaDisplay(course);
                return Text(gpaText, style: _gpaStyle(gpaText, cs));
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuickOverview(RankData? rankData, {required bool compact}) {
    Widget card(String label, String value, IconData icon, Color color) {
      return _QuickMetricCard(
        icon: icon,
        color: color,
        label: label,
        value: value,
      );
    }

    final gpa = card('GPA', rankData?.pjxfjd ?? 'N/A', Icons.school_rounded, const Color(0xFF8B5CF6));
    final classRank = card('班级排名', rankData?.bjpm ?? 'N/A', Icons.groups_rounded, const Color(0xFFF59E0B));
    final majorRank = card('专业排名', rankData?.pm ?? 'N/A', Icons.emoji_events_rounded, const Color(0xFF6366F1));
    final courses = card('修读课程', rankData?.countnum ?? 'N/A', Icons.menu_book_rounded, const Color(0xFF10B981));

    return LayoutBuilder(
      key: const ValueKey('grades-compact-overview'),
      builder: (context, constraints) {
        final twoColumns = compact || constraints.maxWidth < 560;
        if (!twoColumns) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: gpa),
              const SizedBox(width: 8),
              Expanded(child: classRank),
              const SizedBox(width: 8),
              Expanded(child: majorRank),
              const SizedBox(width: 8),
              Expanded(child: courses),
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: gpa),
                const SizedBox(width: 8),
                Expanded(child: classRank),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: majorRank),
                const SizedBox(width: 8),
                Expanded(child: courses),
              ],
            ),
          ],
        );
      },
    );
  }

  String _gpaDisplay(GradeCourse course) =>
      CoreGpaUtil.passFailDisplayLabel(course) ?? course.avgGpa;

  TextStyle _gpaStyle(String gpa, ColorScheme cs) {
    if (gpa == 'P') {
      return const TextStyle(
        fontWeight: FontWeight.w700,
        color: Color(0xFF10B981),
      );
    }
    if (gpa == 'F') {
      return const TextStyle(
        fontWeight: FontWeight.w700,
        color: Color(0xFFEF4444),
      );
    }
    final v = double.tryParse(gpa);
    Color c = cs.onSurface;
    if (v != null) {
      if (v >= 4.0) {
        c = const Color(0xFF10B981);
      } else if (v >= 3.3) {
        c = const Color(0xFF3B82F6);
      } else if (v >= 2.0) {
        c = const Color(0xFFF59E0B);
      } else {
        c = const Color(0xFFEF4444);
      }
    }
    return TextStyle(fontWeight: FontWeight.w700, color: c);
  }
}

/// 单个学期的汇总统计
class _SemesterStat {
  /// 学期名（如“2025-2026学年秋季学期”）
  final String term;

  /// 该学期课程门数（含 PF 制、无学分/无绩点的课程）
  final int count;

  /// 参与 GPA 计算的课程数（有学分且有学分绩点，且不是 PF 制）
  final int countedCourses;

  /// 参与 GPA 计算的学分合计（不含 PF 制课程）
  final double credits;

  /// 参与 GPA 计算的学分绩点合计（不含 PF 制课程）
  final double jdSum;

  /// 该学期 PF 制（通过/不通过）课程门数，不计入 GPA
  final int passFailCourses;

  /// 学期 GPA = Σ学分绩点 ÷ Σ学分；无有效课程时为 null
  final double? gpa;

  const _SemesterStat({
    required this.term,
    required this.count,
    required this.countedCourses,
    required this.credits,
    required this.jdSum,
    required this.passFailCourses,
    required this.gpa,
  });
}

/// 成绩单顶端紧凑指标卡：高度 76–96，数字 28–36，图标与标签克制展示。
class _QuickMetricCard extends StatelessWidget {
  const _QuickMetricCard({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final Color color;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final compact = isCompactLayout(context);
    return Container(
      key: ValueKey('grades-quick-metric-$label'),
      constraints: BoxConstraints(minHeight: compact ? 76 : 86),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 14,
        vertical: compact ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: AppShape.groupFill(cs),
        borderRadius: BorderRadius.circular(compact ? 14 : 18),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Icon(icon, size: compact ? 15 : 17, color: color),
              SizedBox(width: compact ? 4 : 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 11.5 : 12.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface.withValues(alpha: .62),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                fontSize: compact ? 28 : 34,
                fontWeight: FontWeight.w800,
                height: 1.1,
                color: cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
