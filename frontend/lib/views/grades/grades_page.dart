import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/platform_info.dart';
import '../../core/service/ui_prefs_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/semester_order.dart';
import '../../providers/grades_provider.dart';
import '../../providers/monitor_provider.dart';
import '../../providers/settings_provider.dart';
import '../../widgets/collapsing_top_bar.dart';
import '../../widgets/feature_gate.dart';
import '../../widgets/note_banner.dart';
import '../scheme/scheme_core.dart';
import 'semester_gpa_trend_chart.dart';

class _CoreRankResponse {
  const _CoreRankResponse({this.data, this.verified = false, this.reason});

  final RankData? data;
  final bool verified;
  final String? reason;
}

final _coreRankProvider = FutureProvider.autoDispose<_CoreRankResponse>((
  ref,
) async {
  ref.watch(settingsProvider.select((s) => s.username));
  ref.watch(gradesProvider);
  final response = await ref.watch(apiClientProvider).getCoreRank();
  final body = response.data;
  if (body is! Map) {
    return const _CoreRankResponse(reason: '暂时无法核对核心排名');
  }
  final verified = body['verified'] == true;
  final rawData = body['data'];
  if (!verified || rawData is! Map) {
    return _CoreRankResponse(
      verified: false,
      reason: body['reason']?.toString() ?? '暂时无法核对核心排名',
    );
  }
  return _CoreRankResponse(
    data: RankData.fromJson(Map<String, dynamic>.from(rawData)),
    verified: true,
  );
});

class GradesPage extends ConsumerStatefulWidget {
  const GradesPage({super.key, this.embedded = false});

  /// 作为「学业发展」首标签挂载时为 true：隐藏独立顶栏并将 3 个快捷开关移至搜索栏位置。
  final bool embedded;

  @override
  ConsumerState<GradesPage> createState() => _GradesPageState();
}

class _GradesPageState extends ConsumerState<GradesPage> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  bool _mobileSearchOpen = false;
  String _semester = '全部';
  final Set<String> _calculationSemesters = <String>{};
  int _sortColumnIndex = 0;
  bool _sortAscending = false;

  /// 范围筛选：false = 全部课程；true = 核心绩课程（白名单∩有效成绩）
  bool _scopeCore = false;

  /// 移动端是否切换为完整横向表格视图（默认 false = 适配窄屏的卡片列表）
  bool _mobileTableView = false;

  /// 是否隐藏所有具体成绩（默认展示，操作会持久化记住）。
  bool _hideScores = false;

  /// 移动端已展开详情的课程 key 集合
  final Set<String> _expandedCourses = <String>{};

  _GradeSummary? _summary;

  @override
  void initState() {
    super.initState();
    _hideScores = UiPrefsService.readBoolPref(
      UiPrefsService.prefGradesHideScores,
      fallback: false,
    );
    Future.microtask(() async {
      await UiPrefsService.ensureLoaded();
      final savedHide = UiPrefsService.readBoolPref(
        UiPrefsService.prefGradesHideScores,
        fallback: false,
      );
      if (mounted && savedHide != _hideScores) {
        setState(() => _hideScores = savedHide);
      }
      if (!mounted) return;
      ref.read(gradesProvider.notifier).fetchGrades();
      ref.read(rankProvider.notifier).fetchRank();
    });
  }

  Future<void> _toggleHideScores() async {
    final next = !_hideScores;
    setState(() => _hideScores = next);
    await UiPrefsService.writeBoolPref(
      UiPrefsService.prefGradesHideScores,
      next,
    );
  }

  String _maskScore(String value) => _hideScores ? '***' : value;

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
    // Provider 每次发布新成绩都会创建新列表。搜索和显示选项不影响统计。
    var summary = _summary;
    if (summary == null ||
        !identical(summary.grades, gradesList) ||
        summary.hideUnknown != hideUnknown) {
      summary = _summary = _GradeSummary(gradesList, hideUnknown);
    }
    final semesterItems = summary.terms;
    final semesterValue = semesterItems.contains(_semester) ? _semester : '全部';
    final coreCount = summary.core.courses.length;
    final coreText = summary.core.gpaText;
    final statSource = summary.all;
    final trendSource = _scopeCore ? summary.coreVisible : statSource;
    final semesterStats = _scopeCore ? summary.coreStats : summary.allStats;
    final calculationTerms = semesterItems.skip(1);
    final (calculationGpa, calculationCoreGpa) = summary.calculate(
      _calculationSemesters,
    );

    final compact = isCompactLayout(context);
    final hPad = compact ? 16.0 : 28.0;

    final headerWidget = Padding(
      padding: EdgeInsets.fromLTRB(
        hPad,
        compact ? 22 : 44,
        hPad,
        compact ? 8 : 12,
      ),
      child: Row(
        children: [
          Text(
            '成绩单',
            style: TextStyle(
              fontSize: compact ? 24 : 28,
              fontWeight: FontWeight.w500,
              color: colorScheme.onSurface,
            ),
          ),
          const Spacer(),
          if (!compact)
            IconButton(
              key: const ValueKey('grades-desktop-hide-scores-button'),
              tooltip: _hideScores ? '显示成绩' : '隐藏成绩',
              style: IconButton.styleFrom(
                backgroundColor: AppShape.insetFill(colorScheme),
                foregroundColor: _hideScores
                    ? colorScheme.primary
                    : colorScheme.onSurface.withValues(alpha: .78),
                shape: const CircleBorder(),
                fixedSize: const Size.square(38),
                minimumSize: const Size.square(38),
                padding: EdgeInsets.zero,
                iconSize: 20,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: _toggleHideScores,
              icon: Icon(
                _hideScores
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 20,
              ),
            ),
          if (compact) ...[
            IconButton(
              key: const ValueKey('grades-hide-scores-button'),
              tooltip: _hideScores ? '显示成绩' : '隐藏成绩',
              style: IconButton.styleFrom(
                backgroundColor: AppShape.insetFill(colorScheme),
                foregroundColor: _hideScores
                    ? colorScheme.primary
                    : colorScheme.onSurface.withValues(alpha: .78),
                shape: const CircleBorder(),
                fixedSize: const Size.square(38),
                minimumSize: const Size.square(38),
                padding: EdgeInsets.zero,
                iconSize: 20,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: _toggleHideScores,
              icon: Icon(
                _hideScores
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 20,
              ),
            ),
            const SizedBox(width: 8),
            if (semesterStats.isNotEmpty)
              FeatureGate(
                flag: FeatureGateService.flag1014SemesterStats,
                fallback: const SizedBox.shrink(),
                child: IconButton(
                  key: const ValueKey('grades-calculator-button'),
                  tooltip: '抽取计算',
                  style: IconButton.styleFrom(
                    backgroundColor: AppShape.insetFill(colorScheme),
                    foregroundColor: _calculationSemesters.isEmpty
                        ? colorScheme.onSurface.withValues(alpha: .78)
                        : colorScheme.primary,
                    shape: const CircleBorder(),
                    fixedSize: const Size.square(38),
                    minimumSize: const Size.square(38),
                    padding: EdgeInsets.zero,
                    iconSize: 20,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => _showCalculationSemesterDialog(
                    calculationTerms.toList(),
                    statSource: statSource,
                  ),
                  icon: Badge(
                    isLabelVisible: _calculationSemesters.isNotEmpty,
                    backgroundColor: colorScheme.primary,
                    smallSize: 6,
                    child: const Icon(Icons.calculate_outlined, size: 20),
                  ),
                ),
              ),
            if (semesterStats.isNotEmpty) const SizedBox(width: 8),
            IconButton(
              key: const ValueKey('grades-table-view-button'),
              tooltip: _mobileTableView ? '卡片视图' : '表格视图',
              style: IconButton.styleFrom(
                backgroundColor: AppShape.insetFill(colorScheme),
                foregroundColor: _mobileTableView
                    ? colorScheme.primary
                    : colorScheme.onSurface.withValues(alpha: .78),
                shape: const CircleBorder(),
                fixedSize: const Size.square(38),
                minimumSize: const Size.square(38),
                padding: EdgeInsets.zero,
                iconSize: 20,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () =>
                  setState(() => _mobileTableView = !_mobileTableView),
              icon: Icon(
                _mobileTableView
                    ? Icons.view_agenda_outlined
                    : Icons.table_chart_outlined,
                size: 20,
              ),
            ),
          ],
        ],
      ),
    );

    final bannerWidget = NoteBanner.warning(
      persistKey: 'grades_core_gpa',
      margin: EdgeInsets.fromLTRB(hPad, 0, hPad, compact ? 10 : 12),
      title: '注意',
      text:
          '由于学校培养方案持续更新，不同年级、专业的课程类别与培养要求可能存在差异，'
          '且培养方案中的课程分类与教务系统实际记录的字段可能不完全对应，'
          '因此本功能的核心绩筛选及平均学分绩点计算结果可能存在一定误差，仅供参考。'
          '请以学校及学院发布的正式文件和教务系统核算结果为准，'
          '并自行核验相关课程的纳入范围及计算结果。',
    );

    final toolbarWidget = Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, compact ? 10 : 12),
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
                fontWeight: FontWeight.w500,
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
                      prefixIcon: const Icon(Icons.search_rounded, size: 16),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              icon: const Icon(Icons.clear_rounded, size: 16),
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
                    onChanged: (value) => setState(() => _searchQuery = value),
                  ),
                ),
              );

              if (compact) {
                const rightControlWidth = 122.0;
                final hasSearch = enabled(FeatureGateService.flag1010Search);
                final hasScope = enabled(FeatureGateService.flag1012CoreRange);
                final hasSemester = enabled(
                  FeatureGateService.flag1011SemesterFilter,
                );
                final hasSort =
                    enabled(FeatureGateService.flag1015Sort) &&
                    !_mobileTableView;

                final scopeDropdown = _filterFrame(
                  key: const ValueKey('grades-scope-frame'),
                  height: controlHeight,
                  borderColor: borderColor,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: DropdownButton<String>(
                      value: _scopeCore ? 'core' : 'all',
                      style: dropdownStyle,
                      dropdownColor: AppShape.overlayFill(colorScheme),
                      elevation: 8,
                      borderRadius: AppShape.outer,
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
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        DropdownMenuItem(
                          value: 'core',
                          child: Text(
                            '核心绩课程',
                            style: dropdownStyle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      onChanged: (value) =>
                          setState(() => _scopeCore = value == 'core'),
                    ),
                  ),
                );

                final semesterDropdown = _filterFrame(
                  key: const ValueKey('grades-semester-frame'),
                  height: controlHeight,
                  borderColor: borderColor,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: DropdownButton<String>(
                      value: semesterValue,
                      style: dropdownStyle,
                      dropdownColor: AppShape.overlayFill(colorScheme),
                      elevation: 8,
                      borderRadius: AppShape.outer,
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
                      onChanged: (value) =>
                          setState(() => _semester = value ?? '全部'),
                    ),
                  ),
                );

                if (widget.embedded) {
                  final searchToggleButton = IconButton(
                    key: const ValueKey('grades-search-toggle-button'),
                    tooltip: _mobileSearchOpen ? '收起搜索' : '搜索课程',
                    style: IconButton.styleFrom(
                      backgroundColor: AppShape.insetFill(colorScheme),
                      foregroundColor:
                          (_mobileSearchOpen || _searchQuery.isNotEmpty)
                          ? colorScheme.primary
                          : colorScheme.onSurface.withValues(alpha: .78),
                      shape: const CircleBorder(),
                      fixedSize: const Size.square(38),
                      minimumSize: const Size.square(38),
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      setState(() {
                        _mobileSearchOpen = !_mobileSearchOpen;
                        if (!_mobileSearchOpen && _searchQuery.isNotEmpty) {
                          _searchController.clear();
                          _searchQuery = '';
                        }
                      });
                    },
                    icon: Icon(
                      _mobileSearchOpen
                          ? Icons.close_rounded
                          : Icons.search_rounded,
                      size: 20,
                    ),
                  );

                  final actionButtons = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasSearch) ...[
                        searchToggleButton,
                        const SizedBox(width: 8),
                      ],
                      IconButton(
                        key: const ValueKey('grades-hide-scores-button'),
                        tooltip: _hideScores ? '显示成绩' : '隐藏成绩',
                        style: IconButton.styleFrom(
                          backgroundColor: AppShape.insetFill(colorScheme),
                          foregroundColor: _hideScores
                              ? colorScheme.primary
                              : colorScheme.onSurface.withValues(alpha: .78),
                          shape: const CircleBorder(),
                          fixedSize: const Size.square(38),
                          minimumSize: const Size.square(38),
                          padding: EdgeInsets.zero,
                          iconSize: 20,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: _toggleHideScores,
                        icon: Icon(
                          _hideScores
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 20,
                        ),
                      ),
                      if (semesterStats.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        FeatureGate(
                          flag: FeatureGateService.flag1014SemesterStats,
                          fallback: const SizedBox.shrink(),
                          child: IconButton(
                            key: const ValueKey('grades-calculator-button'),
                            tooltip: '抽取计算',
                            style: IconButton.styleFrom(
                              backgroundColor: AppShape.insetFill(colorScheme),
                              foregroundColor: _calculationSemesters.isEmpty
                                  ? colorScheme.onSurface.withValues(
                                      alpha: .78,
                                    )
                                  : colorScheme.primary,
                              shape: const CircleBorder(),
                              fixedSize: const Size.square(38),
                              minimumSize: const Size.square(38),
                              padding: EdgeInsets.zero,
                              iconSize: 20,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => _showCalculationSemesterDialog(
                              calculationTerms.toList(),
                              statSource: statSource,
                            ),
                            icon: Badge(
                              isLabelVisible: _calculationSemesters.isNotEmpty,
                              backgroundColor: colorScheme.primary,
                              smallSize: 6,
                              child: const Icon(
                                Icons.calculate_outlined,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 8),
                      IconButton(
                        key: const ValueKey('grades-table-view-button'),
                        tooltip: _mobileTableView ? '卡片视图' : '表格视图',
                        style: IconButton.styleFrom(
                          backgroundColor: AppShape.insetFill(colorScheme),
                          foregroundColor: _mobileTableView
                              ? colorScheme.primary
                              : colorScheme.onSurface.withValues(alpha: .78),
                          shape: const CircleBorder(),
                          fixedSize: const Size.square(38),
                          minimumSize: const Size.square(38),
                          padding: EdgeInsets.zero,
                          iconSize: 20,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => setState(
                          () => _mobileTableView = !_mobileTableView,
                        ),
                        icon: Icon(
                          _mobileTableView
                              ? Icons.view_agenda_outlined
                              : Icons.table_chart_outlined,
                          size: 20,
                        ),
                      ),
                    ],
                  );

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          actionButtons,
                          if (hasScope) ...[
                            const Spacer(),
                            SizedBox(
                              width: rightControlWidth,
                              child: scopeDropdown,
                            ),
                          ],
                        ],
                      ),
                      if (hasSearch &&
                          (_mobileSearchOpen || _searchQuery.isNotEmpty)) ...[
                        const SizedBox(height: 10),
                        searchControl,
                      ],
                      if (hasSemester || hasSort) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            if (hasSemester) Expanded(child: semesterDropdown),
                            if (hasSemester && hasSort)
                              const SizedBox(width: 8),
                            if (hasSort)
                              SizedBox(
                                width: rightControlWidth,
                                child: _buildMobileSortChip(
                                  colorScheme,
                                  height: controlHeight,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasSearch || hasScope)
                      Row(
                        children: [
                          if (hasSearch) Expanded(child: searchControl),
                          if (hasSearch && hasScope) const SizedBox(width: 8),
                          if (hasScope)
                            hasSearch
                                ? SizedBox(
                                    width: rightControlWidth,
                                    child: scopeDropdown,
                                  )
                                : Expanded(child: scopeDropdown),
                        ],
                      ),
                    if ((hasSearch || hasScope) && (hasSemester || hasSort))
                      const SizedBox(height: 10),
                    if (hasSemester || hasSort)
                      Row(
                        children: [
                          if (hasSemester) Expanded(child: semesterDropdown),
                          if (hasSemester && hasSort) const SizedBox(width: 8),
                          if (hasSort)
                            SizedBox(
                              width: rightControlWidth,
                              child: _buildMobileSortChip(
                                colorScheme,
                                height: controlHeight,
                              ),
                            ),
                        ],
                      ),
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
                    borderRadius: AppShape.outer,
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
                    borderRadius: AppShape.outer,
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
                      child: Text(coreLabel, maxLines: 1, style: coreStyle),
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

    final statsWidget = !compact && semesterStats.isNotEmpty
        ? FeatureGate(
            flag: FeatureGateService.flag1014SemesterStats,
            child: _buildExtractionCalculator(
              colorScheme: colorScheme,
              borderColor: borderColor,
              terms: calculationTerms.toList(),
              statSource: statSource,
              averageGpa: calculationGpa,
              coreAverageGpa: calculationCoreGpa,
              compact: false,
            ),
          )
        : const SizedBox.shrink();

    // 成绩单顶端概览：多端统一为大圆角整合容器
    // （趋势折线图 + 平均绩点/核心绩点/专业排名 + 班级排名/修读课程/累计查询）。
    final rankData = ref.watch(rankProvider).asData?.value;
    final scopedRank = _scopeCore && gradesList.isNotEmpty
        ? ref.watch(_coreRankProvider)
        : null;
    final totalQueries = ref.watch(
      monitorProvider.select((s) => s.totalQueries),
    );
    final compactHeaderWidget = Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, compact ? 10 : 12),
      child: _buildMobileOverview(
        colorScheme: colorScheme,
        rankData: _scopeCore ? scopedRank?.asData?.value.data : rankData,
        overallGpa: rankData?.pjxfjd,
        coreCount: trendSource.length,
        rankPending: scopedRank?.isLoading ?? false,
        rankFailed:
            _scopeCore &&
            ((scopedRank?.hasError ?? false) ||
                (scopedRank?.asData?.value.verified == false)),
        rankMessage: _scopeCore
            ? ((scopedRank?.hasError ?? false)
                  ? '暂时无法核对核心排名'
                  : scopedRank?.asData?.value.reason)
            : null,
        coreText: coreText,
        totalQueries: totalQueries,
        trendPoints: _scopeCore ? summary.corePoints : summary.allPoints,
        selectedTerm: semesterValue,
        isLoading: gradesAsync.isLoading && gradesList.isEmpty,
        compact: compact,
      ),
    );

    final sorted = summary.rows(
      _scopeCore,
      semesterValue,
      _searchQuery,
      _sortColumnIndex,
      _sortAscending,
    );

    String emptyMessage() => _searchQuery.isNotEmpty
        ? '无匹配结果'
        : _scopeCore
        ? '核心绩课程在当前筛选下暂无有效成绩'
        : _semester != '全部'
        ? '该学期暂无成绩数据'
        : '暂无成绩数据';

    // 移动端：整页采用 CustomScrollView 统一上下滚动，顶部导航栏随滚动连续折叠。
    if (compact) {
      final topInset = MediaQuery.paddingOf(context).top;
      final mobileTrailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const ValueKey('grades-hide-scores-button'),
            tooltip: _hideScores ? '显示成绩' : '隐藏成绩',
            style: IconButton.styleFrom(
              backgroundColor: AppShape.insetFill(colorScheme),
              foregroundColor: _hideScores
                  ? colorScheme.primary
                  : colorScheme.onSurface.withValues(alpha: .78),
              shape: const CircleBorder(),
              fixedSize: const Size.square(38),
              minimumSize: const Size.square(38),
              padding: EdgeInsets.zero,
              iconSize: 20,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: _toggleHideScores,
            icon: Icon(
              _hideScores
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 20,
            ),
          ),
          const SizedBox(width: 8),
          if (semesterStats.isNotEmpty) ...[
            FeatureGate(
              flag: FeatureGateService.flag1014SemesterStats,
              fallback: const SizedBox.shrink(),
              child: IconButton(
                key: const ValueKey('grades-calculator-button'),
                tooltip: '抽取计算',
                style: IconButton.styleFrom(
                  backgroundColor: AppShape.insetFill(colorScheme),
                  foregroundColor: _calculationSemesters.isEmpty
                      ? colorScheme.onSurface.withValues(alpha: .78)
                      : colorScheme.primary,
                  shape: const CircleBorder(),
                  fixedSize: const Size.square(38),
                  minimumSize: const Size.square(38),
                  padding: EdgeInsets.zero,
                  iconSize: 20,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _showCalculationSemesterDialog(
                  calculationTerms.toList(),
                  statSource: statSource,
                ),
                icon: Badge(
                  isLabelVisible: _calculationSemesters.isNotEmpty,
                  backgroundColor: colorScheme.primary,
                  smallSize: 6,
                  child: const Icon(Icons.calculate_outlined, size: 20),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          IconButton(
            key: const ValueKey('grades-table-view-button'),
            tooltip: _mobileTableView ? '卡片视图' : '表格视图',
            style: IconButton.styleFrom(
              backgroundColor: AppShape.insetFill(colorScheme),
              foregroundColor: _mobileTableView
                  ? colorScheme.primary
                  : colorScheme.onSurface.withValues(alpha: .78),
              shape: const CircleBorder(),
              fixedSize: const Size.square(38),
              minimumSize: const Size.square(38),
              padding: EdgeInsets.zero,
              iconSize: 20,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () =>
                setState(() => _mobileTableView = !_mobileTableView),
            icon: Icon(
              _mobileTableView
                  ? Icons.view_agenda_outlined
                  : Icons.table_chart_outlined,
              size: 20,
            ),
          ),
        ],
      );

      return Scaffold(
        body: SafeArea(
          top: false,
          child: CustomScrollView(
            slivers: [
              if (!widget.embedded)
                SliverPersistentHeader(
                  pinned: true,
                  delegate: CollapsingTopBarDelegate(
                    title: '成绩单',
                    topInset: topInset,
                    horizontalPadding: hPad,
                    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                    titleColor: colorScheme.onSurface,
                    expandedHeight: 64,
                    collapsedHeight: 50,
                    expandedFontSize: 24,
                    collapsedFontSize: 18,
                    expandedBottomOffset: 8,
                    trailing: mobileTrailing,
                    revisionKey: (
                      _hideScores,
                      _mobileTableView,
                      _calculationSemesters.isNotEmpty,
                      semesterStats.isNotEmpty,
                    ),
                  ),
                ),
              SliverToBoxAdapter(child: compactHeaderWidget),
              SliverToBoxAdapter(child: bannerWidget),
              SliverToBoxAdapter(child: toolbarWidget),
              ...gradesAsync.when(
                data: (_) {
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
                        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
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

    // 桌面端：整页支持上下滚动，表头滚动至顶部（保留合理间距）后固定，表内数据继续滚动。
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
              data: (_) {
                if (sorted.isEmpty) {
                  return [
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Text(
                          emptyMessage(),
                          style: TextStyle(
                            color: colorScheme.onSurface.withValues(alpha: .35),
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ];
                }

                return [
                  SliverLayoutBuilder(
                    builder: (context, constraints) {
                      final available =
                          constraints.crossAxisExtent - hPad * 2 - 2;
                      final widths = _adaptiveWidths(available);
                      final tableWidth =
                          widths.fold<double>(0, (a, b) => a + b) +
                          _tableChrome;
                      final contentWidth = tableWidth < available
                          ? available
                          : tableWidth;
                      const headerHeight = 56.0;
                      const pinnedTopGap = 12.0;

                      final headerTable = Container(
                        height: headerHeight,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHigh,
                          borderRadius: const BorderRadius.vertical(
                            top: AppShape.largeRadius,
                          ),
                        ),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: contentWidth,
                            child: DataTable(
                              sortColumnIndex: _sortColumnIndex,
                              sortAscending: _sortAscending,
                              headingRowHeight: headerHeight,
                              headingRowColor: WidgetStateProperty.all(
                                colorScheme.surfaceContainerHigh,
                              ),
                              headingTextStyle: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: colorScheme.onSurface,
                              ),
                              columnSpacing: 8,
                              horizontalMargin: 8,
                              columns: _headColumnsFor(widths),
                              rows: const [],
                            ),
                          ),
                        ),
                      );

                      return SliverMainAxisGroup(
                        slivers: [
                          SliverPersistentHeader(
                            pinned: true,
                            delegate: _DesktopTableHeaderDelegate(
                              height: headerHeight + pinnedTopGap,
                              topGap: pinnedTopGap,
                              horizontalPadding: hPad,
                              backgroundColor: Theme.of(
                                context,
                              ).scaffoldBackgroundColor,
                              revisionKey: (
                                _sortColumnIndex,
                                _sortAscending,
                                contentWidth,
                                colorScheme.surfaceContainerHigh,
                              ),
                              child: headerTable,
                            ),
                          ),
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 20),
                            sliver: SliverToBoxAdapter(
                              child: Container(
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  color: colorScheme.surface,
                                  borderRadius: const BorderRadius.vertical(
                                    bottom: AppShape.largeRadius,
                                  ),
                                ),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: SizedBox(
                                    width: contentWidth,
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
                              ),
                            ),
                          ),
                        ],
                      );
                    },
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
                      style: TextStyle(color: colorScheme.error, fontSize: 14),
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
        // 输入框与下拉框统一复用内容卡片大圆角规范，以表面色差区分层级。
        color: AppShape.insetFill(Theme.of(context).colorScheme),
        borderRadius: AppShape.outer,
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

  Widget _buildMobileSortChip(ColorScheme cs, {double height = 40}) {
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
      borderRadius: AppShape.outer,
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
        height: height,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppShape.insetFill(cs),
          borderRadius: AppShape.outer,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              _sortAscending
                  ? Icons.arrow_upward_rounded
                  : Icons.arrow_downward_rounded,
              size: 15,
              color: cs.primary,
            ),
            const SizedBox(width: 5),
            Text(
              currentLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AppTheme.sansFontFamily,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: cs.onSurface.withValues(alpha: .82),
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
    final radius = AppShape.segmented(
      first: index == 0,
      last: index == total - 1,
    );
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
                            fontWeight: FontWeight.w500,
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
                            _maskScore(gpaText),
                            style:
                                (_hideScores
                                        ? TextStyle(
                                            fontWeight: FontWeight.w500,
                                            color: cs.onSurface.withValues(
                                              alpha: .55,
                                            ),
                                          )
                                        : _gpaStyle(gpaText, cs))
                                    .copyWith(
                                      fontSize: 17,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                          );
                        },
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _hideScores || c.zcj.isEmpty
                            ? _maskScore(c.zcj.isEmpty ? '-' : c.zcj)
                            : '${c.zcj}${double.tryParse(c.zcj) != null ? ' 分' : ''}',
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
                      _detailPill(cs, '平时成绩', _maskScore(c.cjxm1)),
                      _detailPill(cs, '期末成绩', _maskScore(c.cjxm3)),
                      _detailPill(cs, '加权成绩', _maskScore(c.zcj)),
                      _detailPill(cs, '学分', c.xf),
                      _detailPill(cs, '学分绩点', _maskScore(c.jd)),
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
      margin: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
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
                colorScheme.surfaceContainerHigh,
              ),
              headingTextStyle: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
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
            fontWeight: FontWeight.w500,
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
    required List<GradeCourse> statSource,
    required double? averageGpa,
    required double? coreAverageGpa,
    bool compact = false,
  }) {
    final gpaText = averageGpa?.toStringAsFixed(2) ?? '-';
    final coreGpaText = coreAverageGpa?.toStringAsFixed(2) ?? '-';
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 0),
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          // 与紧随其后的学期统计卡统一使用内容卡片大圆角与同一层表面色。
          color: colorScheme.surfaceContainerHigh,
          borderRadius: AppShape.outer,
        ),
        child: Row(
          children: [
            Text(
              '抽取计算',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: colorScheme.onSurface,
              ),
            ),
            const SizedBox(width: 14),
            OutlinedButton.icon(
              onPressed: () =>
                  _showCalculationSemesterDialog(terms, statSource: statSource),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                side: BorderSide(color: borderColor),
                shape: const StadiumBorder(),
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

  Future<void> _showCalculationSemesterDialog(
    List<String> terms, {
    required List<GradeCourse> statSource,
  }) async {
    final pending = Set<String>.of(_calculationSemesters);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final scheme = Theme.of(context).colorScheme;
          final selectedCourses = statSource
              .where((course) => pending.contains(course.xnxq))
              .toList();
          final previewGpa = _GradeSummary._weightedGpa(selectedCourses);
          final previewCoreGpa = CoreGpaUtil.analyze(selectedCourses).gpa;
          final previewGpaText = previewGpa?.toStringAsFixed(2) ?? '-';
          final previewCoreText = previewCoreGpa?.toStringAsFixed(2) ?? '-';
          return AlertDialog(
            backgroundColor: AppShape.overlayFill(scheme),
            surfaceTintColor: Colors.transparent,
            title: Text(
              '抽取计算',
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: scheme.onSurface,
              ),
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 460),
              child: SizedBox(
                width: double.maxFinite,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: AppShape.insetFill(scheme),
                        borderRadius: AppShape.outer,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _dialogPreviewMetric(
                              scheme,
                              '选中学期均绩',
                              previewGpaText,
                            ),
                          ),
                          Expanded(
                            child: _dialogPreviewMetric(
                              scheme,
                              '核心课均绩',
                              previewCoreText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: terms.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppShape.gapInner),
                        itemBuilder: (context, index) {
                          final term = terms[index];
                          final selected = pending.contains(term);
                          final itemRadius = AppShape.segmented(
                            first: index == 0,
                            last: index == terms.length - 1,
                          );
                          return Material(
                            color: selected
                                ? scheme.secondaryContainer
                                : scheme.surface,
                            borderRadius: itemRadius,
                            clipBehavior: Clip.antiAlias,
                            child: CheckboxListTile(
                              value: selected,
                              shape: RoundedRectangleBorder(
                                borderRadius: itemRadius,
                              ),
                              controlAffinity: ListTileControlAffinity.leading,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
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
                  ],
                ),
              ),
            ),
            actions: [
              if (pending.isNotEmpty)
                TextButton(
                  onPressed: () => setDialogState(() => pending.clear()),
                  child: const Text('清空'),
                ),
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

  Widget _dialogPreviewMetric(ColorScheme scheme, String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: scheme.onSurface.withValues(alpha: .58),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w500,
            color: scheme.onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  // ---------- 成绩表：冻结表头（表头表 + 数据表共用列宽） ----------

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
          Center(
            child: Text(_maskScore(course.cjxm1.isEmpty ? '-' : course.cjxm1)),
          ),
        ),
        DataCell(
          Center(
            child: Text(_maskScore(course.cjxm3.isEmpty ? '-' : course.cjxm3)),
          ),
        ),
        DataCell(
          Center(
            child: Text(_maskScore(course.zcj.isEmpty ? '-' : course.zcj)),
          ),
        ),
        DataCell(
          Center(child: Text(_maskScore(course.jd.isEmpty ? '-' : course.jd))),
        ),
        DataCell(
          Center(
            child: Builder(
              builder: (context) {
                final gpaText = _gpaDisplay(course);
                return Text(
                  _maskScore(gpaText),
                  style: _hideScores
                      ? TextStyle(
                          fontWeight: FontWeight.w500,
                          color: cs.onSurface.withValues(alpha: .55),
                        )
                      : _gpaStyle(gpaText, cs),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  /// 多端整合概览容器：
  /// 单个大圆角容器内依次展示：
  /// 1. 顶部紧凑学期绩点趋势折线图（点击筛选 / 长按查看详情）；
  /// 2. 桌面端单行展示全部 6 项指标；移动端分两行展示（3+3）。
  Widget _buildMobileOverview({
    required ColorScheme colorScheme,
    required RankData? rankData,
    required String? overallGpa,
    required int coreCount,
    required bool rankPending,
    required bool rankFailed,
    String? rankMessage,
    required String coreText,
    required int totalQueries,
    required List<SemesterGpaPoint> trendPoints,
    required String selectedTerm,
    required bool isLoading,
    required bool compact,
  }) {
    final avgGpa = _maskScore(overallGpa ?? '-');
    final missingRank = rankPending
        ? '…'
        : rankFailed
        ? '--'
        : '-';
    final classRank = _maskScore(rankData?.bjpm ?? missingRank);
    final majorRank = _maskScore(rankData?.pm ?? missingRank);
    final courseCount = _scopeCore
        ? coreCount.toString()
        : rankData?.countnum ?? '-';
    final showRankWarning =
        _scopeCore &&
        !rankPending &&
        rankFailed &&
        (rankMessage ?? '').isNotEmpty;

    return Container(
      key: const ValueKey('grades-compact-overview'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: AppShape.outer,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trendPoints.isNotEmpty) ...[
            FeatureGate(
              flag: FeatureGateService.flag1014SemesterStats,
              fallback: const SizedBox.shrink(),
              child: SemesterGpaTrendChart(
                key: ValueKey(_scopeCore),
                points: trendPoints,
                selectedTerm: selectedTerm,
                hideScores: _hideScores,
                playIntroAnimation: !isLoading,
                onSelectTerm: (term) => setState(() {
                  _semester = _semester == term ? '全部' : term;
                }),
              ),
            ),
            const SizedBox(height: 2),
          ],
          if (!compact) ...[
            Row(
              children: [
                Expanded(
                  child: _mobilePrimaryMetric(colorScheme, '平均绩点', avgGpa),
                ),
                Expanded(
                  child: _mobilePrimaryMetric(
                    colorScheme,
                    '核心绩点',
                    _maskScore(coreText),
                  ),
                ),
                Expanded(
                  child: _mobilePrimaryMetric(
                    colorScheme,
                    _scopeCore ? '专业排名（核心）' : '专业排名',
                    majorRank,
                  ),
                ),
                Expanded(
                  child: _mobilePrimaryMetric(
                    colorScheme,
                    _scopeCore ? '班级排名（核心）' : '班级排名',
                    classRank,
                  ),
                ),
                Expanded(
                  child: _mobilePrimaryMetric(
                    colorScheme,
                    _scopeCore ? '修读课程（核心）' : '修读课程',
                    courseCount,
                  ),
                ),
                Expanded(
                  child: _mobilePrimaryMetric(
                    colorScheme,
                    '累计查询',
                    '$totalQueries',
                  ),
                ),
              ],
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: _mobilePrimaryMetric(colorScheme, '平均绩点', avgGpa),
                ),
                Expanded(
                  child: _mobilePrimaryMetric(
                    colorScheme,
                    '核心绩点',
                    _maskScore(coreText),
                  ),
                ),
                Expanded(
                  child: _mobilePrimaryMetric(
                    colorScheme,
                    _scopeCore ? '专业排名（核心）' : '专业排名',
                    majorRank,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _mobileSecondaryMetric(
                    colorScheme,
                    _scopeCore ? '班级排名（核心）' : '班级排名',
                    classRank,
                  ),
                ),
                Expanded(
                  child: _mobileSecondaryMetric(
                    colorScheme,
                    _scopeCore ? '修读课程（核心）' : '修读课程',
                    courseCount,
                  ),
                ),
                Expanded(
                  child: _mobileSecondaryMetric(
                    colorScheme,
                    '累计查询',
                    '$totalQueries',
                  ),
                ),
              ],
            ),
          ],
          if (showRankWarning) ...[
            const SizedBox(height: 6),
            Text(
              rankMessage!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _mobilePrimaryMetric(ColorScheme cs, String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w400,
              color: cs.onSurface.withValues(alpha: .58),
            ),
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
              fontSize: 28,
              height: 1.12,
              fontWeight: FontWeight.w500,
              color: cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }

  Widget _mobileSecondaryMetric(ColorScheme cs, String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w400,
              color: cs.onSurface.withValues(alpha: .54),
            ),
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
              fontSize: 15,
              height: 1.15,
              fontWeight: FontWeight.w500,
              color: cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }

  String _gpaDisplay(GradeCourse course) =>
      CoreGpaUtil.passFailDisplayLabel(course) ?? course.avgGpa;

  TextStyle _gpaStyle(String gpa, ColorScheme cs) {
    final green = cs.brightness == Brightness.dark
        ? const Color(0xFF34D399)
        : const Color(0xFF047857);
    if (gpa == 'P') {
      return TextStyle(
        fontWeight: FontWeight.w700,
        color: green,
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
        c = green;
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

/// 桌面端吸顶表头委托：滚动到顶部后保留 [topGap] 间距并固定，表内数据继续向上滚动。
class _DesktopTableHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _DesktopTableHeaderDelegate({
    required this.height,
    required this.topGap,
    required this.horizontalPadding,
    required this.backgroundColor,
    required this.revisionKey,
    required this.child,
  });

  final double height;
  final double topGap;
  final double horizontalPadding;
  final Color backgroundColor;
  final Object revisionKey;
  final Widget child;

  @override
  double get maxExtent => height;

  @override
  double get minExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return ColoredBox(
      color: backgroundColor,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          topGap,
          horizontalPadding,
          0,
        ),
        child: child,
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _DesktopTableHeaderDelegate oldDelegate) {
    return oldDelegate.height != height ||
        oldDelegate.topGap != topGap ||
        oldDelegate.horizontalPadding != horizontalPadding ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.revisionKey != revisionKey ||
        oldDelegate.child != child;
  }
}

class _GradeSummary {
  _GradeSummary(this.grades, this.hideUnknown);
  final List<GradeCourse> grades;
  final bool hideUnknown;
  late final terms = [
    '全部',
    ...SemesterOrder.sortDesc({
      for (final g in grades)
        if (g.xnxq.isNotEmpty) g.xnxq,
    }),
  ];
  late final core = CoreGpaUtil.analyze(grades);
  List<GradeCourse> _visible(List<GradeCourse> list) =>
      hideUnknown ? list.where((g) => g.kcname != '未知课程').toList() : list;
  late final all = _visible(grades);
  late final coreVisible = _visible(core.courses);
  late final allStats = _semesterStats(all);
  late final coreStats = _semesterStats(coreVisible);

  late final allPoints = _points(allStats);
  late final corePoints = _points(coreStats);
  static List<SemesterGpaPoint> _points(List<_SemesterStat> semesterStats) => [
    for (final stat in semesterStats.reversed)
      SemesterGpaPoint(
        term: stat.term,
        count: stat.count,
        credits: stat.credits,
        gpa: stat.gpa,
      ),
  ];
  (bool, String, String, int, bool)? _lastFilter;
  late List<GradeCourse> _rows;

  List<GradeCourse> rows(
    bool coreOnly,
    String semesterValue,
    String search,
    int column,
    bool ascending,
  ) {
    final query = search.toLowerCase();
    final filter = (coreOnly, semesterValue, query, column, ascending);
    if (filter == _lastFilter) return _rows;
    final trendSource = coreOnly ? coreVisible : all;
    final sorted = trendSource
        .where(
          (g) =>
              (semesterValue == '全部' || g.xnxq == semesterValue) &&
              (query.isEmpty || g.kcname.toLowerCase().contains(query)),
        )
        .toList();
    int compare(GradeCourse a, GradeCourse b) => column == 0
        ? SemesterOrder.compareAsc(a.xnxq, b.xnxq)
        : a.kcname.compareTo(b.kcname);
    if (column < 2) {
      sorted.sort((a, b) => ascending ? compare(a, b) : -compare(a, b));
    } else {
      double value(GradeCourse g) =>
          double.tryParse(switch (column) {
            2 => g.xf,
            3 => g.cjxm1,
            4 => g.cjxm3,
            5 => g.zcj,
            6 => g.jd,
            _ => g.avgGpa,
          }) ??
          0;
      final keys = {for (final g in sorted) g: value(g)};
      sorted.sort(
        (a, b) => ascending
            ? keys[a]!.compareTo(keys[b]!)
            : keys[b]!.compareTo(keys[a]!),
      );
    }
    _lastFilter = filter;
    return _rows = sorted;
  }

  Set<String> _selection = {};
  (double?, double?) _result = (null, null);
  (double?, double?) calculate(Set<String> selected) {
    if (_selection.length != selected.length ||
        !_selection.containsAll(selected)) {
      _selection = Set.of(selected);
      final courses = all.where((c) => selected.contains(c.xnxq)).toList();
      _result = (_weightedGpa(courses), CoreGpaUtil.analyze(courses).gpa);
    }
    return _result;
  }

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
  static double? _weightedGpa(Iterable<GradeCourse> courses) {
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
}
