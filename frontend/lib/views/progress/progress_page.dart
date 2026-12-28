import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/curriculum_choice_dialog.dart';
import '../../backend/service/planning/course_matcher.dart';
import '../../backend/service/planning/in_progress_service.dart'
    show
        RequirementOption,
        inheritableManualLinks,
        isValidRequirementKey,
        requirementOptions;
import '../../backend/service/planning/planning_snapshot.dart';
import '../../core/network/api_client.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/grades_provider.dart';
import '../../providers/planning_provider.dart';
import '../../providers/settings_provider.dart';
import '../../widgets/feature_gate.dart';
import '../../widgets/beta_badge.dart';
import '../../widgets/course_guide_dialog.dart';
import '../../widgets/glass_card.dart';
import '../../widgets/note_banner.dart';
import '../../widgets/toast_host.dart';
import '../scheme/scheme_page.dart' show kCurriculumGrades;
import '../academic_planning/forecast_planning_panel.dart';
import 'career_hours.dart';
import 'major_picker.dart';
import 'progress_core.dart';
import 'policy_points.dart';
import 'progress_store.dart';

/// “修读进度”页：把成绩单摊到培养方案的模块与子项上，算出学分进度。
///
/// 三层数据：成绩单（kcname/xf/kclbname/zcj）、本地解释（类别覆盖 + 实践项勾选
/// + 自定义组合）、培养方案（assets/curricula/curriculum_plan.json，离线构建产物）。
class ProgressPage extends ConsumerStatefulWidget {
  const ProgressPage({super.key, this.embedded = false});

  /// 嵌入 [AcademicPlanningPage] 时去掉本页标题、Scaffold/SafeArea 与外层留白。
  /// 默认 false：独立构造仍是一个完整页面。
  final bool embedded;

  @override
  ConsumerState<ProgressPage> createState() => _ProgressPageState();
}

class PlanningActions extends ConsumerStatefulWidget {
  const PlanningActions({super.key});
  @override
  ConsumerState<PlanningActions> createState() => _PlanningActionsState();
}
class _PlanningActionsState extends ConsumerState<PlanningActions> {
  bool _openingCurriculum = false;
  // ---------- 培养方案 PDF 入口（与“方案计算”页同一套规则） ----------

  /// 账号年级：取学号前四位，只认已部署的年级。
  String? get _curriculumGrade {
    final username = ref.read(settingsProvider).username.trim();
    final grade = username.length >= 4 ? username.substring(0, 4) : '';
    return kCurriculumGrades.contains(grade) ? grade : null;
  }

  Future<void> _openCurriculum() async {
    final grade = _curriculumGrade;
    if (grade == null) {
      ToastHost().show('当前登录账号未匹配可用培养方案');
      return;
    }
    final choice = await showCurriculumChoice(context);
    if (!mounted || choice == null) return;
    setState(() => _openingCurriculum = true);
    try {
      await ApiClient().openCurriculum(top: choice == CurriculumChoice.top);
    } catch (_) {
      if (mounted) ToastHost().show('打开失败：请检查网络条件后重试。');
    } finally {
      if (mounted) setState(() => _openingCurriculum = false);
    }
  }
  @override
  Widget build(BuildContext context) {
    ref.watch(settingsProvider.select((s) => s.username));
    return ValueListenableBuilder<Map<String, bool>>(
      valueListenable: FeatureGateService.instance.states,
      builder: (context, _, _) {
        final actions = <Widget>[];
        if (featureEnabled(FeatureGateService.flag1024Curriculum)) {
          final grade = _curriculumGrade;
          actions.add(
            OutlinedButton.icon(
              style: CourseGuideButton.denseStyle,
              onPressed: _openingCurriculum || grade == null
                  ? null
                  : _openCurriculum,
              icon: _openingCurriculum
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.menu_book_outlined, size: 16),
              label: Text(
                '培养方案',
              ),
            ),
          );
        }
        if (featureEnabled(FeatureGateService.flag1102ProgressCourseGuide)) {
          actions.add(const CourseGuideButton(dense: true));
        }
        if (actions.isEmpty) {
          return const SizedBox.shrink();
        }
        return FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                SizedBox(height: 32, child: actions[i]),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ProgressPageState extends ConsumerState<ProgressPage> {
  static const String _feedbackUrl = 'https://v.wjx.cn/vm/ObkWPDK.aspx#';

  final _career = CareerHours();

  ({String account, num hours})? _careerResult;
  num? get _careerHours {
    final result = _careerResult;
    return result?.account == ref.read(settingsProvider).username.trim()
        ? result?.hours
        : null;
  }

  bool _queryingCareerHours = false;

  int? get _requiredCareerHours => switch (_year) {
    '2023' || '2024' => 8,
    '2025' || '2026' => 30,
    _ => null,
  };

  bool _isCareerItem(ItemProgress item) =>
      item.item.name == '职业生涯规划' || item.item.name == '职业生涯教育';

  Future<void> _queryCareerHours() async {
    if (!featureEnabled(FeatureGateService.flag1100CareerHours)) return;
    final account = ref.read(settingsProvider).username.trim();
    if (account.isEmpty) return;
    setState(() => _queryingCareerHours = true);
    try {
      final hours = await _career.query(context, account);
      if (mounted &&
          hours != null &&
          ref.read(settingsProvider).username.trim() == account &&
          featureEnabled(FeatureGateService.flag1100CareerHours)) {
        setState(() => _careerResult = (account: account, hours: hours));
      }
    } on Exception {
      // Keep the last successful value when refresh fails.
    } on StateError {
      // The service returned a response other than an hours result.
    } finally {
      if (mounted) setState(() => _queryingCareerHours = false);
    }
  }

  Widget _careerPracticeRow(ColorScheme cs) {
    final style = _courseDetailStyle(cs);
    final required = _requiredCareerHours;
    final completed = _careerHours;
    final completedText = completed == null ? '学时待查询' : '已修读$completed学时';
    final requiredText = required == null ? '修读要求待确认' : '要求修读$required学时';
    final note = _year == '2026' ? '（待考证，仅供参考）' : '';
    return Padding(
      padding: const EdgeInsets.only(left: 24, top: 6),
      child: Row(
        children: [
          Expanded(child: Text('职业生涯规划（实践）', style: style)),
          Expanded(
            flex: 2,
            child: Text(
              '$completedText，$requiredText$note',
              style: style,
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _queryingCareerHours ? null : _queryCareerHours,
                child: const Text('查询', style: TextStyle(fontSize: 12)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  CurriculumPlan? _plan;
  String? _year;

  /// 为空表示用户还没选专业——此时不出任何进度数据。
  String? _majorName;
  ProgressState _state = ProgressState();
  bool _loading = true;
  bool _beta = false;
  Timer? _saveTimer;


  /// 顶部两则可关闭通知的实际显示状态。两者都隐藏时不保留通知区间距。
  bool _graduationWarningVisible = true;
  bool _aestheticReminderVisible = true;

  /// 已展开的子项 key（`模块/子项`），默认全部收起。
  final Set<String> _expanded = <String>{};

  /// “待归类课程”区域的页内跳转锚点。
  final GlobalKey _unmatchedAnchorKey = GlobalKey();

  /// 体测计算器：大一到大四四个学年分的输入框，第五个是毕业成绩。
  final List<TextEditingController> _fitCtrl =
      List<TextEditingController>.generate(4, (_) => TextEditingController());
  final TextEditingController _fitResultCtrl = TextEditingController();

  /// 反推出来的空框下限提示，与 [_fitCtrl] 一一对应。
  List<String> _fitHints = List<String>.filled(4, '');

  /// 防止正反向计算互相触发。
  bool _fitSyncing = false;

  @override
  void initState() {
    super.initState();
    _boot();
    _loadFlags();
  }

  @override
  void dispose() {
    _flushSave();
    for (final c in _fitCtrl) {
      c.dispose();
    }
    _fitResultCtrl.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    final plan = await CurriculumPlan.load();
    final username = ref.read(settingsProvider).username.trim();
    final grade = username.length >= 4 ? username.substring(0, 4) : '';
    final years = plan.gradeList;
    final year = years.contains(grade)
        ? grade
        : (years.isNotEmpty ? years.last : '');
    final beta = ProgressStore.loadAdvancedClassify();
    if (year.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final majors = plan.years[year] ?? const <PlanMajor>[];
    final saved = ProgressStore.loadMajor(year);
    // 记住上次选的专业，但**不**替用户挑一个：没选过就是没选。
    final majorName = majors.any((m) => m.name == saved) ? saved : null;
    final state = majorName == null
        ? ProgressState()
        : ProgressStore.load(year, majorName);
    if (!mounted) return;
    setState(() {
      _plan = plan;
      _year = year;
      _majorName = majorName;
      _state = state;
      _beta = beta;
      _loading = false;
    });
    // 成绩单可能还没被别的页面拉过，这里补一次；已有数据则不重置。
    if (ref.read(gradesProvider) is! AsyncData) {
      Future.microtask(() => ref.read(gradesProvider.notifier).fetchGrades());
    }
  }

  void _switchYear(String year) {
    final plan = _plan;
    if (plan == null) return;
    _flushSave();
    final majors = plan.years[year] ?? const <PlanMajor>[];
    final saved = ProgressStore.loadMajor(year);
    final majorName = majors.any((m) => m.name == saved) ? saved : null;
    setState(() {
      _year = year;
      _majorName = majorName;
      _state = majorName == null
          ? ProgressState()
          : ProgressStore.load(year, majorName);
      _expanded.clear();
    });
  }

  Future<void> _pickMajor() async {
    final year = _year;
    final plan = _plan;
    if (year == null || plan == null) return;
    final majors = plan.years[year] ?? const <PlanMajor>[];
    if (majors.isEmpty) return;
    final picked = await showMajorPicker(
      context,
      majors: [for (final m in majors) m.name],
      current: _majorName,
    );
    if (picked == null || picked == _majorName) return;
    _flushSave();
    setState(() {
      _majorName = picked;
      _state = ProgressStore.load(year, picked);
      _expanded.clear();
    });
    ProgressStore.saveMajor(year, picked);
  }

  void _inheritManualLink(
    PlanMajor major,
    String kth,
    String key, {
    bool unlinked = false,
  }) {
    if (!mounted) return;
    if (!unlinked && !isValidRequirementKey(major, key)) return;
    if (_state.overrides.containsKey(kth) ||
        _state.unclassified[kth] == true ||
        _state.excluded[kth] == true ||
        _state.inheritHandled[kth] == true) {
      return;
    }
    setState(() {
      if (unlinked) {
        _state.unclassified[kth] = true;
      } else {
        _state.overrides[kth] = key;
      }
    });
    _persist(immediate: true);
  }

  void _scheduleInheritManualLinks(
    PlanMajor major,
    List<GradeCourse> grades,
  ) {
    if (grades.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final overlay = ref.read(planningOverlayProvider);
      if (overlay.courses.isEmpty) return;
      for (final link in inheritableManualLinks(
        courses: overlay.courses,
        grades: grades,
      )) {
        _inheritManualLink(
          major,
          link.officialKth,
          link.requirementKey,
          unlinked: link.unlinked,
        );
      }
    });
  }

  String? _pendingSaveYear;
  String? _pendingSaveMajor;
  ProgressState? _pendingSaveState;

  void _flushSave() {
    if (_saveTimer == null) return;
    _saveTimer?.cancel();
    _saveTimer = null;
    final year = _pendingSaveYear;
    final major = _pendingSaveMajor;
    final snapshot = _pendingSaveState;
    _pendingSaveYear = null;
    _pendingSaveMajor = null;
    _pendingSaveState = null;
    if (year != null && major != null && snapshot != null) {
      ProgressStore.save(year, major, snapshot);
    }
  }

  /// 写盘：明确的用户操作立即落盘；文本框等高频输入使用防抖并固定快照，
  /// 防止快速切换专业或退出页面时丢失或串写。
  void _persist({bool immediate = false}) {
    final year = _year;
    final major = _majorName;
    if (year == null || major == null) return;
    final snapshot = ProgressState.fromJson(_state.toJson());
    _saveTimer?.cancel();
    if (immediate) {
      _saveTimer = null;
      _pendingSaveYear = null;
      _pendingSaveMajor = null;
      _pendingSaveState = null;
      ProgressStore.save(year, major, snapshot);
      return;
    }
    _pendingSaveYear = year;
    _pendingSaveMajor = major;
    _pendingSaveState = snapshot;
    _saveTimer = Timer(const Duration(milliseconds: 350), _flushSave);
  }

  void _setOverride(String kth, String? key) {
    setState(() {
      if (key == null) {
        _state.overrides.remove(kth);
      } else {
        // 用户重新指派了子项：这门课的人工否决（待归类 / 排除）一并撤销。
        _state.overrides[kth] = key;
        _state.unclassified.remove(kth);
        _state.excluded.remove(kth);
      }
    });
    _persist(immediate: true);
  }

  /// × 取消归类：把这门课从自动归好的子项里踢回“待归类课程”，等用户重新指派。
  ///
  /// 记的是 kth 级的人工否决，所以刷新成绩、重进页面后自动规则也不会再抢回去。
  void _unclassify(String kth) {
    setState(() {
      _state.overrides.remove(kth);
      _state.excluded.remove(kth);
      _state.unclassified[kth] = true;
    });
    _persist(immediate: true);
  }

  /// - 排除：不参与学分计算，但课程本身仍留在成绩单里，随时可以恢复。
  void _exclude(String kth) {
    setState(() {
      _state.overrides.remove(kth);
      _state.unclassified.remove(kth);
      _state.excluded[kth] = true;
    });
    _persist(immediate: true);
  }

  /// ↑ 恢复为待归类：从“已排除课程”退出来，回到待指派状态。
  void _backToUnmatched(String kth) {
    setState(() {
      _state.excluded.remove(kth);
      _state.unclassified[kth] = true;
    });
    _persist(immediate: true);
  }

  /// 勾 恢复自动归类：清掉这门课的全部人工决定，交还给自动规则，并标记不再重新继承旧的在修人工归属。
  void _restoreAuto(String kth) {
    setState(() {
      _state.excluded.remove(kth);
      _state.unclassified.remove(kth);
      _state.overrides.remove(kth);
      _state.inheritHandled[kth] = true;
    });
    _persist(immediate: true);
  }

  void _toggleManual(String key, bool value) {
    setState(() => _state.manual[key] = value);
    _persist(immediate: true);
  }

  void _toggleExpanded(String key) {
    setState(() {
      if (!_expanded.remove(key)) _expanded.add(key);
    });
  }

  void _setBeta(bool value) {
    setState(() => _beta = value);
    ProgressStore.saveAdvancedClassify(value);
  }

  Future<void> _openFeedback() async {
    final ok = await openExternalUrl(_feedbackUrl);
    if (!ok) {
      ToastHost().show('无法打开链接');
    }
  }



  /// 读取本机学时与积分开关；失败时保留现有状态。
  Future<void> _loadFlags() async {
    try {
      final r = await ApiClient().getDeveloperFlags();
      final raw = r.data is Map ? r.data['flags'] : null;
      if (!mounted || raw is! Map) return;
      FeatureGateService.instance.applyLocalProgressFlags(
        Map<dynamic, dynamic>.from(raw),
      );
    } catch (_) {
      // 静默：读不到就退回单按钮
    }
  }



  PlanMajor? get _major {
    final plan = _plan;
    final year = _year;
    final name = _majorName;
    if (plan == null || year == null || name == null) return null;
    for (final m in plan.years[year] ?? const <PlanMajor>[]) {
      if (m.name == name) return m;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final gradesAsync = ref.watch(gradesProvider);
    final major = _major;
    final compact = isCompactLayout(context);
    final hPad = compact ? 16.0 : 28.0;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.embedded) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '修读进度',
                style: TextStyle(
                  fontSize: compact ? 26 : 28,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(width: 10),
              FeatureGate(
                flag: FeatureGateService.flag1056ProgressBetaBadge,
                child: const BetaBadge(fontSize: 12),
              ),
            ],
          ),
        ],
        if (!widget.embedded) const PlanningActions(),
              // 合规提示常驻：不给“不再显示”也不给“叉”。
              NoteBanner.warning(
                persistKey: 'progress_disclaimer',
                dismissible: false,
                text:
                    '下列进度仅供参考，请务必手动核对培养方案的要求，'
                    '避免影响您的学业。如您发现错漏，请联系开发者↗\uFE0E便于我们尽快修复错误。',
                linkText: '联系开发者↗\uFE0E',
                onLinkTap: _openFeedback,
              ),
              SizedBox(height: compact ? 10 : 16),
              ..._buildProgressNotices(compact: compact),
              if (_graduationWarningVisible || _aestheticReminderVisible)
                SizedBox(height: compact ? 10 : 16),
              _buildSelectors(cs),
              const SizedBox(height: 16),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_year == null)
                _hint(cs, '当前账号没有匹配到培养方案年级')
              else if (major == null)
                _buildEmpty(cs)
              else
                // 进度条虚线、不及格过滤等开关是直接读 service 的，
                // 这里跟着同一份 states 重建，远程切换后立刻生效。
                ValueListenableBuilder<Map<String, bool>>(
                  valueListenable: FeatureGateService.instance.states,
                  builder: (context, gateStates, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FeatureGate(
                        flag: FeatureGateService.flag1026ProgressBeta,
                        child: _buildBetaSwitch(cs),
                      ),
                      ..._buildBody(cs, major, gradesAsync),
                    ],
                  ),
                ),
      ],
    );

    // 嵌入模式：去掉 Scaffold/SafeArea 与外层 padding，由父页统一提供滚动。
    // 注意：外部仍由同一个 State 持有，切标签不会丢表单/滚动状态。
    if (widget.embedded) {
      return content;
    }

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(hPad, compact ? 30 : 44, hPad, 32),
          child: content,
        ),
      ),
    );
  }

  // ---------- 年级 / 专业 ----------

  Widget _buildSelectors(ColorScheme cs) {
    final plan = _plan;
    final years = plan?.gradeList ?? const <String>[];
    return Row(
      children: [
        _selector(
          cs,
          label: '年级',
          child: DropdownButton<String>(
            value: _year,
            style: _dropdownStyle(cs),
            dropdownColor: AppShape.overlayFill(cs),
            elevation: 8,
            borderRadius: AppShape.inner,
            menuMaxHeight: 300,
            isExpanded: true,
            alignment: AlignmentDirectional.centerStart,
            underline: const SizedBox(),
            isDense: true,
            items: [
              for (final y in years)
                DropdownMenuItem(value: y, child: Text('$y 级')),
            ],
            onChanged: (v) {
              if (v != null && v != _year) _switchYear(v);
            },
          ),
        ),
        const SizedBox(width: AppShape.gapGroup),
        Expanded(
          child: _selector(
            cs,
            label: '专业',
            child: InkWell(
              onTap: _pickMajor,
              borderRadius: AppShape.inner,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _majorName ?? '选择专业',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: _dropdownStyle(cs).copyWith(
                        color: _majorName == null
                            ? cs.onSurface.withValues(alpha: .5)
                            : cs.onSurface,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.unfold_more,
                    size: 16,
                    color: cs.onSurface.withValues(alpha: .5),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _selector(
    ColorScheme cs, {
    required String label,
    required Widget child,
  }) {
    final box = Container(
      height: 40,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppShape.insetFill(cs),
        borderRadius: AppShape.inner,
      ),
      child: child,
    );
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontFamily: AppTheme.sansFontFamily,
              fontSize: 14,
              color: cs.onSurface.withValues(alpha: .6),
            ),
          ),
          const SizedBox(width: 6),
          // 年级只有三个选项，定宽即可；专业名长度差异大，必须吃掉剩余宽度。
          if (label == '年级')
            SizedBox(width: isCompactLayout(context) ? 88 : 128, child: box)
          else
            Expanded(child: box),
        ],
      ),
    );
  }

  TextStyle _dropdownStyle(ColorScheme cs) => TextStyle(
    fontFamily: AppTheme.sansFontFamily,
    fontSize: 13,
    color: cs.onSurface,
  );

  Widget _hint(ColorScheme cs, String text) {
    return GlassCard(
      child: Text(text, style: TextStyle(fontSize: 14, color: cs.onSurface)),
    );
  }

  Widget _buildEmpty(ColorScheme cs) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '先选择专业，再查看修读进度',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: cs.onSurface.withValues(alpha: .85),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _pickMajor,
            icon: const Icon(Icons.search, size: 16),
            label: const Text('选择专业'),
          ),
        ],
      ),
    );
  }

  Widget _buildBetaSwitch(ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppShape.gapGroup),
      child: GlassCard(
        padding: const EdgeInsets.fromLTRB(20, 6, 12, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '高级分类（Beta）',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface.withValues(alpha: .8),
                ),
              ),
            ),
            Switch(
              value: _beta,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: _setBeta,
            ),
          ],
        ),
      ),
    );
  }

  // ---------- 主体 ----------

  List<Widget> _buildBody(
    ColorScheme cs,
    PlanMajor major,
    AsyncValue<List<GradeCourse>> gradesAsync,
  ) {
    final grades = gradesAsync.asData?.value ?? const <GradeCourse>[];
    final result = computeProgress(
      major: major,
      grades: grades,
      overrides: _state.overrides,
      manual: _state.manual,
      rules: _state.rules,
      excluded: _state.excluded,
      unclassified: _state.unclassified,
    );
    final unmatchedEnabled = featureEnabled(
      FeatureGateService.flag1097UnmatchedAssign,
    );
    final fitnessEnabled = featureEnabled(FeatureGateService.flag1027Fitness);
    final rulesEnabled = featureEnabled(FeatureGateService.flag1028MatchRules);

    final forecastEnabled = featureEnabled(
      FeatureGateService.flag1112ForecastPlanning,
    );
    // 即使关闭了预计进度面板，正式成绩出现后也要继承用户在在修期间作出的手动归属或“不计入”决定。
    _scheduleInheritManualLinks(major, grades);
    final estimate = forecastEnabled
        ? computePlanningEstimate(
            official: result,
            courses: ref.watch(planningOverlayProvider).courses,
            allGrades: grades,
          )
        : null;

    return <Widget>[
      _buildOverall(cs, result, estimate: estimate),
      const SizedBox(height: AppShape.gapGroup),
      if (forecastEnabled) ...[
        ForecastPlanningPanel(
          major: major,
          result: result,
          rules: _state.rules,
          onInheritManualLink: (kth, key) =>
              _inheritManualLink(major, kth, key),
        ),
        const SizedBox(height: AppShape.gapGroup),
      ],
      for (final module in result.modules) ...[
        _buildModule(cs, module, estimate: estimate),
        const SizedBox(height: AppShape.gapGroup),
      ],
      if (result.unmatched.isNotEmpty && unmatchedEnabled) ...[
        _buildUnmatched(
          cs,
          major,
          result.unmatched,
          result.matchDetails,
        ),
        const SizedBox(height: AppShape.gapGroup),
      ],
      if (result.excluded.isNotEmpty && unmatchedEnabled) ...[
        _buildExcluded(cs, result.excluded),
        const SizedBox(height: AppShape.gapGroup),
      ],
      if (fitnessEnabled) _buildFitness(cs),
      if (fitnessEnabled && rulesEnabled)
        const SizedBox(height: AppShape.gapGroup),
      if (rulesEnabled) _buildRules(cs, major, grades),
    ];
  }

  /// 放在页首合规提示之后，确保用户先看到使用边界与分类规则。
  List<Widget> _buildProgressNotices({bool compact = false}) {
    return <Widget>[
      NoteBanner.warning(
        persistKey: 'progress_graduation_warning',
        title: '注意',
        text:
            '请关注劳动教育理论、劳动教育实践，职业生涯规划实践，'
            '体测四年加权成绩必须大于等于 50 分等可能造成毕业隐患的项目。',
        onVisibilityChanged: (visible) =>
            _setNoticeVisibility(graduationWarning: visible),
      ),
      if (_graduationWarningVisible && _aestheticReminderVisible)
        SizedBox(height: compact ? 10 : 16),
      NoteBanner.info(
        persistKey: 'progress_aesthetic_practice_reminder',
        title: '温馨提示',
        text:
            '1. 本程序仅根据成绩单中的课程名称、类别、学分等信息进行自动归类，不能替代学院或教务系统的正式审核\n'
            '2. 对于培养方案中存在课程范围、课程门数、类别上限、活动认定、实践要求或课程类别变更等条件的项目，程序无法仅凭成绩单自动判断是否符合要求，请您结合所在年级、专业的培养方案自行核验并按需手动调整课程归类。\n'
            '3. 您可能因个人兴趣跨专业或超额修读选修课程。这些课程可能未被计入当前项目、被标为待归类，或超过当前项目可计入的学分上限，但这并不代表该课程成绩无效，亦不代表无法计入其他项目。您可以尝试在教务系统允许的时候更改课程类别，具体以教务系统开放时间内的申请结果及所在学院的认定为准。\n'
            '4. 以美育课为例，如您已修读一门 2 学分的美育课程，通常已满足美育模块的学分要求；美育实践不应再重复计入该模块。如选择“美育理论 1 学分 + 美育实践 1 学分”的学习方式，则须分别满足两部分要求。不同年级、专业的具体规定可能不同，请以您的培养方案为准。\n'
            '5. 建议您自行着重核对美育、劳动、体育、职业生涯规划等表述差异较大或含糊不清的课程类别。',
        emphasisText: '请您手动校对每一门课程的归属，本程序不能作为认证毕业的依据，亦不对您错误使用本程序造成的任何后果承担任何责任。',
        emphasisColor: AppTheme.error,
        onVisibilityChanged: (visible) =>
            _setNoticeVisibility(aestheticReminder: visible),
      ),
    ];
  }

  void _setNoticeVisibility({
    bool? graduationWarning,
    bool? aestheticReminder,
  }) {
    final nextGraduation = graduationWarning ?? _graduationWarningVisible;
    final nextAesthetic = aestheticReminder ?? _aestheticReminderVisible;
    if (nextGraduation == _graduationWarningVisible &&
        nextAesthetic == _aestheticReminderVisible) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _graduationWarningVisible = nextGraduation;
      _aestheticReminderVisible = nextAesthetic;
    });
  }

  Widget _buildOverall(
    ColorScheme cs,
    ProgressResult result, {
    PlanningEstimate? estimate,
  }) {
    final compact = isCompactLayout(context);
    final expectedRatio =
        (estimate != null && estimate.expectedAdditionalCredits > 0)
            ? estimate.expectedRatio
            : null;
    final pct = Text(
      '${(result.ratio * 100).toStringAsFixed(1)}%',
      style: TextStyle(
        fontSize: compact ? 32 : 40,
        fontWeight: FontWeight.w500,
        color: cs.primary,
        height: 1.1,
      ),
    );
    return GlassCard(
      backgroundColor: cs.surfaceContainerHigh,
      padding: EdgeInsets.all(compact ? 16 : 20),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(
                      child: Text(
                        result.major.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: cs.onSurface.withValues(alpha: .88),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    pct,
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '已修 ${_fmt(result.earned)} 分，要求修读 ${_fmt(result.required)} 分',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface.withValues(alpha: .58),
                  ),
                ),
                const SizedBox(height: 10),
                _bar(cs, result.ratio, expectedRatio: expectedRatio),
                if (result.unmatched.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '待归类 ${result.unmatched.length} 门课程',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.warning,
                        ),
                      ),
                      TextButton(
                        onPressed: _scrollToUnmatched,
                        style: TextButton.styleFrom(
                          foregroundColor: cs.primary,
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          minimumSize: const Size(0, 20),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          '，去归类 ↗\uFE0E',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            result.major.name,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurface.withValues(alpha: .85),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '已修 ${_fmt(result.earned)} 分，要求修读 ${_fmt(result.required)} 分',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurface.withValues(alpha: .58),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _bar(cs, result.ratio, expectedRatio: expectedRatio),
                      if (result.unmatched.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '待归类 ${result.unmatched.length} 门课程',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: AppTheme.warning,
                              ),
                            ),
                            TextButton(
                              onPressed: _scrollToUnmatched,
                              style: TextButton.styleFrom(
                                foregroundColor: cs.primary,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                minimumSize: const Size(0, 20),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: const Text(
                                '，去归类 ↗\uFE0E',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 20),
                pct,
              ],
            ),
    );
  }

  /// 模块内的段间距：只留 5px，让页面底色透出来形成细分割，不画线。
  static const double _segmentGap = 5;

  /// 一个模块 = 一串纵向相接的分段。
  ///
  /// 首段是模块名与进度条，其余每段是一个子项；段与段之间只留
  /// [_segmentGap] 的底色缝隙，圆角按位置自适应（首段上大下小、中间段四角
  /// 全小、末段上小下大），整串读起来是一个整体而不是若干张悬浮卡片。
  Widget _buildModule(
    ColorScheme cs,
    ModuleProgress module, {
    PlanningEstimate? estimate,
  }) {
    final count = module.items.length + 1;
    BorderRadius shapeAt(int i) =>
        AppShape.segmented(first: i == 0, last: i == count - 1);
    double moduleExpectedAdd = 0;
    if (estimate != null && estimate.expectedByItem.isNotEmpty) {
      for (final it in module.items) {
        moduleExpectedAdd += estimate.expectedByItem[it.key] ?? 0;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < count; i++) ...[
          if (i > 0) const SizedBox(height: _segmentGap),
          _segment(
            cs,
            shape: shapeAt(i),
            // 分段的圆角要同时交给 InkWell，否则 hover 的水波纹是直角。
            child: i == 0
                ? _moduleHeader(cs, module, expectedAdd: moduleExpectedAdd)
                : _buildItem(
                    cs,
                    module.items[i - 1],
                    shape: shapeAt(i),
                    expectedAdd: estimate?.expectedByItem[module.items[i - 1].key] ?? 0,
                  ),
          ),
        ],
      ],
    );
  }

  /// 分段的外壳：只有底色与自适应圆角，没有描边和阴影。
  Widget _segment(
    ColorScheme cs, {
    required BorderRadius shape,
    required Widget child,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppShape.groupFill(cs),
        borderRadius: shape,
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _moduleHeader(
    ColorScheme cs,
    ModuleProgress module, {
    double expectedAdd = 0,
  }) {
    final compact = isCompactLayout(context);
    final moduleExpectedRatio = (expectedAdd > 0 && module.required > 0)
        ? ((module.earned + expectedAdd) / module.required).clamp(0.0, 1.0)
        : null;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        compact ? 16 : 20,
        16,
        compact ? 16 : 20,
        14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    module.module.name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurface.withValues(alpha: .85),
                    ),
                  ),
                  if (module.satisfied) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.check_circle, size: 16, color: AppTheme.success),
                  ],
                ],
              ),
              Text(
                expectedAdd > 0
                    ? '已修 ${_fmt(module.earned)} 分，要求修读 ${_fmt(module.required)} 分  预计 +${_fmt(expectedAdd)} 分'
                    : '已修 ${_fmt(module.earned)} 分，要求修读 ${_fmt(module.required)} 分',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface.withValues(alpha: .58),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _bar(cs, module.ratio, expectedRatio: moduleExpectedRatio),
        ],
      ),
    );
  }

  Widget _buildItem(
    ColorScheme cs,
    ItemProgress item, {
    BorderRadius? shape,
    double expectedAdd = 0,
  }) {
    if (!_isCareerItem(item) && !item.isSituationAndPolicy) {
      return _buildItemContent(cs, item, shape: shape, expectedAdd: expectedAdd);
    }
    ref.watch(settingsProvider.select((settings) => settings.username));
    return ValueListenableBuilder(
      valueListenable: FeatureGateService.instance.states,
      builder: (context, _, _) =>
          _buildItemContent(cs, item, shape: shape, expectedAdd: expectedAdd),
    );
  }

  Widget _buildItemContent(
    ColorScheme cs,
    ItemProgress item, {
    BorderRadius? shape,
    double expectedAdd = 0,
  }) {
    final career =
        _isCareerItem(item) &&
        featureEnabled(FeatureGateService.flag1100CareerHours);
    final satisfied =
        item.satisfied &&
        (!career ||
            (_careerHours != null &&
                _requiredCareerHours != null &&
                _careerHours! >= _requiredCareerHours!));
    final expanded = _expanded.contains(item.key);
    final canExpand = career || item.courses.isNotEmpty;
    final compact = isCompactLayout(context);
    // 只有需要自己勾选的实践环节才铺培养方案原文，普通课程铺上去太吵。
    final requirement = item.manualCapable ? item.item.requirement : '';
    return InkWell(
      onTap: canExpand ? () => _toggleExpanded(item.key) : null,
      borderRadius: shape,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 14 : 20,
          compact ? 10 : 7,
          compact ? 14 : 20,
          compact ? 10 : 7,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (compact) ...[
              Row(
                children: [
                  _stateIcon(cs, item, satisfied: satisfied),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: satisfied
                            ? FontWeight.w500 : FontWeight.w400,
                        color: cs.onSurface.withValues(
                          alpha: satisfied ? .9 : .72,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (canExpand)
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      size: 18,
                      color: cs.onSurface.withValues(alpha: .4),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(left: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _itemLabel(item),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurface.withValues(
                          alpha: satisfied ? .58 : .46,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _itemBar(cs, item, expectedAdd: expectedAdd),
                  ],
                ),
              ),
            ] else
              Row(
                children: [
                  _stateIcon(cs, item, satisfied: satisfied),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: satisfied
                            ? FontWeight.w500 : FontWeight.w400,
                        color: cs.onSurface.withValues(
                          alpha: satisfied ? .9 : .72,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  // “已修 x 分，要求修读 y 分”与进度条一起靠右对齐，
                  // 所有子项在同一列上收尾；文字与条都用低饱和色，
                  // 避免进度信息比课程名更抢眼。
                  SizedBox(
                    width: 220,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          expectedAdd > 0
                              ? '${_itemLabel(item)}  预计 +${_fmt(expectedAdd)} 分'
                              : _itemLabel(item),
                          textAlign: TextAlign.right,
                          softWrap: true,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withValues(
                              alpha: satisfied ? .58 : .46,
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        _itemBar(cs, item, expectedAdd: expectedAdd),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  // 可展开的放箭头；不可展开的用一条短横线占住同样宽度，
                  // 这样所有子项右侧的文本与进度条都落在同一列上。
                  if (canExpand)
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: cs.onSurface.withValues(alpha: .4),
                    )
                  else
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: Center(
                        child: Container(
                          width: 9,
                          height: 1.5,
                          color: cs.onSurface.withValues(alpha: .16),
                        ),
                      ),
                    ),
                ],
              ),
            if (requirement.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 28, top: 3),
                child: Text(
                  requirement,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.45,
                    color: cs.onSurface.withValues(alpha: .42),
                  ),
                ),
              ),
            if (item.isSituationAndPolicy) _situationPoints(cs, item),
            if (expanded && item.courses.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 6),
                child: FeatureGate(
                  flag: FeatureGateService.flag1096ItemDetail,
                  child: _buildCourseGroups(cs, item),
                ),
              ),
            if (career && expanded) _careerPracticeRow(cs),
          ],
        ),
      ),
    );
  }

  Widget _situationPoints(ColorScheme cs, ItemProgress item) {
    final online = featureEnabled(FeatureGateService.flag1101PolicyPoints);
    final account = PolicyPoints.resolveAccount(ref.read(settingsProvider).username);
    final style = _courseDetailStyle(cs);
    return ValueListenableBuilder<int>(
      valueListenable: PolicyPoints.revision,
      builder: (context, _, _) {
        final result = PolicyPoints.cachedFor(account);
        final scores = result?.account == account ? result?.scores : null;
        return Padding(
          padding: const EdgeInsets.only(left: 24, top: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 24,
                      runSpacing: 8,
                      children: [
                        _situationScore('形势与政策讲座', online, scores?.lecture, style),
                        _situationScore('形势与政策研讨', online, scores?.seminar, style),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Checkbox(
                    value: item.situationLectureDone && item.situationSeminarDone,
                    semanticLabel: '我已手动确认',
                    onChanged: (value) => _confirmSituation(item, value ?? false),
                  ),
                  const Text('我已手动确认', style: TextStyle(fontSize: 12)),
                ],
              ),
              if (online)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '由于美育讲座被混在其中且系统未做属性上的区分，此处展示的数据可能有误。建议您手动核对每个讲座的明细。',
                    textAlign: TextAlign.left,
                    style: style,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _confirmSituation(ItemProgress item, bool confirmed) {
    setState(() {
      _state.manual[item.situationLectureKey] = confirmed;
      _state.manual[item.situationSeminarKey] = confirmed;
    });
    _persist();
  }

  Widget _situationScore(
    String label,
    bool online,
    int? points,
    TextStyle style,
  ) {
    final earned = points == null ? '积分待查询' : '已获得$points积分';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12)),
        if (online) Text('$earned，要求获得80积分', style: style),
      ],
    );
  }

  /// 状态图标：修满打勾；修了没修满画圆圈；一门都没修才是横线。
  Widget _stateIcon(
    ColorScheme cs,
    ItemProgress item, {
    required bool satisfied,
  }) {
    final career =
        _isCareerItem(item) &&
        featureEnabled(FeatureGateService.flag1100CareerHours);
    if (career && _careerHours == null) {
      return Icon(Icons.question_mark, size: 16, color: cs.error);
    }
    if (!career && item.manualCapable) {
      return SizedBox(
        width: 20,
        height: 20,
        child: Checkbox(
          value: item.manualDone,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onChanged: (v) => _toggleManual(item.key, v ?? false),
        ),
      );
    }
    if (satisfied) {
      return Icon(Icons.check, size: 16, color: AppTheme.success);
    }
    if (career || item.partial) {
      return Icon(
        Icons.radio_button_unchecked,
        size: 15,
        color: cs.onSurface.withValues(alpha: .5),
      );
    }
    return Icon(
      Icons.remove,
      size: 16,
      color: cs.onSurface.withValues(alpha: .3),
    );
  }

  /// 展开后的课程明细：多个分组时先给分组标题，单组时直接平铺。
  Widget _buildCourseGroups(ColorScheme cs, ItemProgress item) {
    final groups = <String, List<GradeCourse>>{};
    for (final course in item.courses) {
      final label = courseGroupLabel(course, item.item.name, _beta);
      groups.putIfAbsent(label, () => <GradeCourse>[]).add(course);
    }
    final entries = groups.entries.toList()
      ..sort((a, b) {
        int rank(String s) => s.startsWith('自选') ? 2 : (s == '必修' ? 0 : 1);
        final byRank = rank(a.key).compareTo(rank(b.key));
        return byRank != 0 ? byRank : a.key.compareTo(b.key);
      });
    final showHeaders = entries.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final entry in entries) ...[
          if (showHeaders)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Row(
                children: [
                  Text(
                    entry.key,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurface.withValues(alpha: .55),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_fmt(_sumCredits(entry.value))} 学分',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withValues(alpha: .4),
                    ),
                  ),
                ],
              ),
            ),
          for (final course in entry.value)
            _buildCourseRow(cs, course, detail: item.matchDetails[course.kth]),
        ],
      ],
    );
  }

  TextStyle _courseDetailStyle(ColorScheme cs) => TextStyle(
    fontSize: 12,
    height: 1.5,
    color: cs.onSurface.withValues(alpha: .62),
  );

  Widget _buildCourseRow(
    ColorScheme cs,
    GradeCourse course, {
    CourseMatchResult? detail,
  }) {
    final failed = isCourseFailed(course);
    final basis = detail?.reason.trim() ?? '';
    return _HoverReveal(
      builder: (hovered) => Padding(
        // 课程名一行接一行时行距太紧会看串行，这里留出 5px 上下呼吸。
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Expanded(
              child: Text(
                course.kcname,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _courseDetailStyle(cs),
              ),
            ),
            if (basis.isNotEmpty)
              Tooltip(
                message: basis,
                child: _SymbolAction(
                  icon: Icons.info_outline,
                  tooltip: basis,
                  onTap: () => ToastHost().show(basis),
                ),
              ),
            // × 取消归类 / - 排除：桌面悬停显现，移动端触屏直接常驻显示以便操作。
            AnimatedOpacity(
              duration: const Duration(milliseconds: 120),
              opacity: (hovered || isMobilePlatform) ? 1 : 0,
              child: IgnorePointer(
                ignoring: !(hovered || isMobilePlatform),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _SymbolAction(
                      icon: Icons.close,
                      tooltip: '取消归类',
                      onTap: () => _unclassify(course.kth),
                    ),
                    _SymbolAction(
                      icon: Icons.remove,
                      tooltip: '排除',
                      onTap: () => _exclude(course.kth),
                    ),
                  ],
                ),
              ),
            ),
            if (failed) ...[const SizedBox(width: 6), _failedTag()],
            const SizedBox(width: 10),
            Text(
              _scoreLabel(course),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: failed
                    ? AppTheme.error
                    : cs.onSurface.withValues(alpha: .55),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 不及格课程在成绩单里仍然存在，但学分不计入进度，需要一个显眼的标注。
  Widget _failedTag() {
    return FeatureGate(
      flag: FeatureGateService.flag1029FailedCourses,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: AppTheme.error.withValues(alpha: .12),
          borderRadius: AppShape.inner,
        ),
        child: Text(
          '不及格（不计学分）',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w500,
            color: AppTheme.error,
          ),
        ),
      ),
    );
  }

  // ---------- 待归类课程 ----------

  /// 待归类课程：自动规则没认出来的，加上用户自己“取消归类”踢回来的。
  ///
  /// 每门课只有两个动作，都用符号：↑ 归入某个子项、- 排除。子项列表放在
  /// 弹层里给出“模块和子项”，选完就落到 overrides，优先级压过自动规则。
  Widget _buildUnmatched(
    ColorScheme cs,
    PlanMajor major,
    List<GradeCourse> courses,
    Map<String, CourseMatchResult> matchDetails,
  ) {
    final options = requirementOptions(major);
    final optionByKey = <String, RequirementOption>{
      for (final o in options) o.key: o,
    };
    return KeyedSubtree(
      key: _unmatchedAnchorKey,
      child: GlassCard(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '待归类课程',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface.withValues(alpha: .85),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.warning.withValues(alpha: .12),
                    borderRadius: AppShape.inner,
                  ),
                  child: Text(
                    '可能需要更改课程类别',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: AppTheme.warning,
                    ),
                  ),
                ),
              ],
            ),
            for (final course in courses)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            course.kcname,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: cs.onSurface),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${course.xf} 学分',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurface.withValues(alpha: .55),
                          ),
                        ),
                        const SizedBox(width: 6),
                        _assignMenu(course.kth, options),
                        _SymbolAction(
                          icon: Icons.remove,
                          tooltip: '排除',
                          onTap: () => _exclude(course.kth),
                        ),
                      ],
                    ),
                    ..._unmatchedMatchHint(
                      cs,
                      course,
                      matchDetails[course.kth],
                      optionByKey,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _unmatchedMatchHint(
    ColorScheme cs,
    GradeCourse course,
    CourseMatchResult? detail,
    Map<String, RequirementOption> optionByKey,
  ) {
    if (detail == null) return const <Widget>[];
    final reason = detail.reason.trim();
    final candidates = <String>[
      for (final key in detail.candidates)
        if (optionByKey.containsKey(key)) key,
    ];
    if (reason.isEmpty && candidates.isEmpty) return const <Widget>[];
    return <Widget>[
      if (reason.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(
            reason,
            style: TextStyle(
              fontSize: 11,
              color: cs.onSurface.withValues(alpha: .48),
            ),
          ),
        ),
      if (candidates.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final key in candidates)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '归入 ${optionByKey[key]!.item}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: () => _setOverride(course.kth, key),
                ),
            ],
          ),
        ),
    ];
  }

  void _scrollToUnmatched() {
    final targetContext = _unmatchedAnchorKey.currentContext;
    if (targetContext == null) return;
    Scrollable.ensureVisible(
      targetContext,
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
      alignment: 0.08,
    );
  }

  // ---------- 已排除课程 ----------

  /// 已排除课程：只是不参与学分累加，成绩单里这门课仍然在，随时可退回。
  Widget _buildExcluded(ColorScheme cs, List<GradeCourse> courses) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '已排除课程',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface.withValues(alpha: .85),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: .06),
                  borderRadius: AppShape.inner,
                ),
                child: Text(
                  '不参与学分计算',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface.withValues(alpha: .55),
                  ),
                ),
              ),
            ],
          ),
          for (final course in courses)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      course.kcname,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurface.withValues(alpha: .6),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${course.xf} 学分',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurface.withValues(alpha: .45),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _SymbolAction(
                    icon: Icons.arrow_upward,
                    tooltip: '恢复为待归类',
                    onTap: () => _backToUnmatched(course.kth),
                  ),
                  _SymbolAction(
                    icon: Icons.check,
                    tooltip: '恢复自动归类',
                    onTap: () => _restoreAuto(course.kth),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _assignMenu(String kth, List<RequirementOption> options) {
    return _SymbolAction(
      icon: Icons.arrow_upward,
      tooltip: '归入某子项',
      onTap: () async {
        final selection = await showRequirementCategoryPicker(
          context,
          options: options,
          currentKey: _state.overrides[kth],
          unmatchedLabel: '保留在待归类课程',
        );
        if (!mounted || selection?.key == null) return;
        _setOverride(kth, selection!.key);
      },
    );
  }
  // ---------- 体测计算器 ----------

  /// 体测计算器：大一到大四四个学年分，按培养方案附录的毕业评定公式
  /// `(a+b+c)*0.5 + d*0.5 = e` 算出毕业成绩（d 为毕业当年）。
  Widget _buildFitness(ColorScheme cs) {
    const labels = <String>['大一', '大二', '大三', '大四'];
    final allFilled = _fitCtrl.every((c) => c.text.trim().isNotEmpty);
    final passed = double.tryParse(_fitResultCtrl.text.trim());
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '体测计算器',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface.withValues(alpha: .85),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (isCompactLayout(context))
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    for (var i = 0; i < 2; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(
                        child: _fitField(
                          cs,
                          label: labels[i],
                          controller: _fitCtrl[i],
                          hint: _fitHints[i].isEmpty ? '分数' : _fitHints[i],
                          onChanged: (_) => _recalcFitness(),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (var i = 2; i < 4; i++) ...[
                      if (i > 2) const SizedBox(width: 8),
                      Expanded(
                        child: _fitField(
                          cs,
                          label: labels[i],
                          controller: _fitCtrl[i],
                          hint: _fitHints[i].isEmpty ? '分数' : _fitHints[i],
                          onChanged: (_) => _recalcFitness(),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                _fitField(
                  cs,
                  label: '毕业成绩（自动计算 / 可反推）',
                  controller: _fitResultCtrl,
                  hint: allFilled ? '自动' : '可反推',
                  onChanged: (_) => _recalcFitness(fromResult: true),
                ),
              ],
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < 4; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: _fitField(
                      cs,
                      label: labels[i],
                      controller: _fitCtrl[i],
                      hint: _fitHints[i].isEmpty ? '分数' : _fitHints[i],
                      onChanged: (_) => _recalcFitness(),
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
                  child: Text(
                    '=',
                    style: TextStyle(
                      fontSize: 13,
                      color: cs.onSurface.withValues(alpha: .5),
                    ),
                  ),
                ),
                Expanded(
                  child: _fitField(
                    cs,
                    label: '毕业成绩',
                    controller: _fitResultCtrl,
                    hint: allFilled ? '自动' : '可反推',
                    onChanged: (_) => _recalcFitness(fromResult: true),
                  ),
                ),
              ],
            ),
          if (passed != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  passed >= 50 ? Icons.check_circle : Icons.error_outline,
                  size: 14,
                  color: passed >= 50 ? AppTheme.success : AppTheme.error,
                ),
                const SizedBox(width: 6),
                Text(
                  passed >= 50
                      ? '毕业成绩 ${_fmt(passed)} 分，达到 50 分要求'
                      : '毕业成绩 ${_fmt(passed)} 分，未达到 50 分要求',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: passed >= 50 ? AppTheme.success : AppTheme.error,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 体测计算器的单个输入框。
  ///
  /// 不自建外框、也不覆盖任何尺寸参数：`TextField` 只用主题里的
  /// `inputDecorationTheme`（`AppShape.inner` 圆角、`outline` 描边、`16/14` 内边距、
  /// 聚焦时主色 2px 描边），与设置页、方案计算页的输入框同款，因此全页只有一层轮廓。
  /// 标题改成框外的灰字，避免浮动 label 在这么窄的列里被截断、把输入区顶高。
  Widget _fitField(
    ColorScheme cs, {
    required String label,
    required TextEditingController controller,
    required String hint,
    required ValueChanged<String> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            height: 1.2,
            color: cs.onSurface.withValues(alpha: .5),
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textAlignVertical: TextAlignVertical.center,
          style: TextStyle(fontSize: 14, height: 1.2, color: cs.onSurface),
          decoration: InputDecoration(hintText: hint),
          onChanged: onChanged,
        ),
      ],
    );
  }

  /// 任一输入变化后重算：正向填 e，反向给空框算下限。
  ///
  /// 公式 `e = (a+b+c)/3 × 0.5 + d × 0.5`，等价于 `a+b+c + 1.5d = 6e`。
  /// 空框落在大一~大三时按平均分反推，落在“毕业成绩”时直接解 d。
  void _recalcFitness({bool fromResult = false}) {
    if (_fitSyncing) return;
    _fitSyncing = true;
    final hints = List<String>.filled(4, '');
    if (fromResult) {
      final target = double.tryParse(_fitResultCtrl.text.trim());
      if (target == null) {
        _fitHints = hints;
      } else {
        final blanks = <int>[];
        for (var i = 0; i < 4; i++) {
          if (double.tryParse(_fitCtrl[i].text.trim()) == null) blanks.add(i);
        }
        if (blanks.isNotEmpty) {
          // 权重：大一~大三各占 1/6，大四占 1/2。
          const weight = [1 / 6, 1 / 6, 1 / 6, 1 / 2];
          var knownWeight = 0.0;
          for (var i = 0; i < 4; i++) {
            if (blanks.contains(i)) continue;
            knownWeight +=
                (double.tryParse(_fitCtrl[i].text.trim()) ?? 0) * weight[i];
          }
          final rest = target - knownWeight;
          // 单个空框的下限：其余空框按满分 100 估，剩下的才是它必须拿到的。
          for (final i in blanks) {
            final others = blanks
                .where((j) => j != i)
                .fold<double>(0, (sum, j) => sum + weight[j] * 100);
            final need = (rest - others) / weight[i];
            hints[i] = '至少 ${_fmt(need < 0 ? 0 : need)}';
          }
        }
        _fitHints = hints;
      }
    } else {
      final values = [for (final c in _fitCtrl) double.tryParse(c.text.trim())];
      if (values.every((v) => v != null)) {
        // 毕业成绩 = 大一至大三平均分 × 50% + 大四 × 50%
        final e =
            (values[0]! + values[1]! + values[2]!) / 3 * 0.5 + values[3]! * 0.5;
        _fitResultCtrl.text = e.toStringAsFixed(1);
      } else {
        _fitResultCtrl.text = '';
      }
      _fitHints = hints;
    }
    _fitSyncing = false;
    setState(() {});
  }

  // ---------- 自定义匹配规则 ----------

  Widget _buildRules(
    ColorScheme cs,
    PlanMajor major,
    List<GradeCourse> grades,
  ) {
    final options = itemOptions(major);
    final lefts = <String>{
      for (final course in grades) course.kcname.trim(),
      for (final course in grades) course.kclbname.trim(),
    }.where((s) => s.isNotEmpty).toList()..sort();
    final rightItems = <String>[
      for (final o in options) o.key,
      ..._extraRightKeys(options),
    ];
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '自定义匹配规则',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: cs.onSurface.withValues(alpha: .85),
            ),
          ),
          for (final rule in _state.rules)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Expanded(child: _ruleText(cs, rule.left)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '=',
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurface.withValues(alpha: .5),
                      ),
                    ),
                  ),
                  Expanded(
                    child: _ruleText(cs, _optionLabel(options, rule.right)),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    onPressed: () {
                      setState(() => _state.rules.remove(rule));
                      _persist();
                    },
                    icon: const Icon(Icons.close, size: 16),
                    tooltip: '删除',
                  ),
                ],
              ),
            ),
          // 左框已选、右框还没选：立刻把这半条规则显示出来，
          // 不要等两边都选完才冒出来。
          if (_pendingLeft.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Expanded(child: _ruleText(cs, _pendingLeft, height: 40)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '=',
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurface.withValues(alpha: .5),
                      ),
                    ),
                  ),
                  Expanded(
                    child: _ruleDropdown(
                      cs,
                      hint: '选择培养方案子项',
                      value: null,
                      items: rightItems,
                      labelOf: (key) => _optionLabel(options, key),
                      onChanged: (v) async {
                        final right = v == _customSentinel
                            ? await _askText('输入培养方案子项名')
                            : v;
                        if (right == null || right.isEmpty) return;
                        _addRule(_pendingLeft, options, right: right);
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    onPressed: () => setState(() => _pendingLeft = ''),
                    icon: const Icon(Icons.close, size: 16),
                    tooltip: '取消',
                  ),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  Expanded(
                    child: _ruleDropdown(
                      cs,
                      hint: '选择课程或类别',
                      value: null,
                      items: lefts,
                      onChanged: (v) async {
                        final left = v == _customSentinel
                            ? await _askText('输入课程名或类别名')
                            : v;
                        if (left == null || left.isEmpty) return;
                        _addRule(left, options);
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '=',
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurface.withValues(alpha: .5),
                      ),
                    ),
                  ),
                  Expanded(
                    child: _ruleDropdown(
                      cs,
                      hint: '先选左侧',
                      value: null,
                      items: rightItems,
                      labelOf: (key) => _optionLabel(options, key),
                      onChanged: null,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 右框还允许直接选已经存在的自定义目标，避免用户被迫重新输入。
  List<String> _extraRightKeys(List<ItemOption> options) {
    final known = {for (final o in options) o.key};
    final extra = <String>{};
    for (final rule in _state.rules) {
      if (!known.contains(rule.right)) extra.add(rule.right);
    }
    return extra.toList()..sort();
  }

  static const String _customSentinel = '\u0000custom';

  /// 左框已选、右框还没选时的暂存值：`（）=（右）` 这一半要能跨两次选择拼起来。
  String _pendingLeft = '';

  void _addRule(String left, List<ItemOption> options, {String? right}) {
    if (right == null) {
      // 只选了左边：记下来，等右框补齐。
      _pendingLeft = left;
      setState(() {});
      return;
    }
    final resolved = _resolveRight(right, options);
    if (resolved == null) {
      ToastHost().show('没有匹配的培养方案子项');
      return;
    }
    setState(() {
      _state.rules.removeWhere((r) => r.left == left);
      _state.rules.add(CustomRule(left: left, right: resolved));
      _pendingLeft = '';
    });
    _persist();
  }

  /// 右框允许自由输入：先按 key 精确匹配，再按“模块和子项”或裸子项名兜底。
  String? _resolveRight(String raw, List<ItemOption> options) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    for (final o in options) {
      if (o.key == text) return o.key;
    }
    for (final o in options) {
      if ('${o.module} / ${o.item}' == text) return o.key;
    }
    final hits = options.where((o) => o.item == text).toList();
    if (hits.length == 1) return hits.first.key;
    return null;
  }

  Future<String?> _askText(String title) async {
    final ctrl = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return value;
  }

  String _optionLabel(List<ItemOption> options, String key) {
    for (final o in options) {
      if (o.key == key) return '${o.module} / ${o.item}';
    }
    return key;
  }

  Widget _ruleText(ColorScheme cs, String text, {double height = 36}) {
    return Container(
      height: height,
      alignment: AlignmentDirectional.centerStart,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: AppShape.insetFill(cs),
        borderRadius: AppShape.inner,
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: cs.onSurface),
      ),
    );
  }

  Widget _ruleDropdown(
    ColorScheme cs, {
    required String hint,
    required String? value,
    required List<String> items,
    required ValueChanged<String?>? onChanged,
    String Function(String)? labelOf,
  }) {
    return Container(
      height: 40,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: AppShape.insetFill(cs),
        borderRadius: AppShape.inner,
      ),
      child: DropdownButton<String>(
        value: value,
        hint: Text(
          hint,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            color: cs.onSurface.withValues(alpha: onChanged == null ? .3 : .45),
          ),
        ),
        style: _dropdownStyle(cs),
        dropdownColor: AppShape.overlayFill(cs),
        elevation: 8,
        borderRadius: AppShape.inner,
        menuMaxHeight: 320,
        isExpanded: true,
        alignment: AlignmentDirectional.centerStart,
        underline: const SizedBox(),
        isDense: true,
        items: [
          for (final item in items)
            DropdownMenuItem(
              value: item,
              child: Text(
                labelOf == null ? item : labelOf(item),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          DropdownMenuItem(
            value: _customSentinel,
            child: Text(
              '自定义…',
              style: TextStyle(
                fontSize: 12.5,
                color: cs.onSurface.withValues(alpha: .6),
              ),
            ),
          ),
        ],
        onChanged: onChanged,
      ),
    );
  }

  // ---------- 小部件 ----------

  /// 总进度条 / 模块进度条。
  ///
  /// 结构：已完成胶囊 + 固定间隙 + 未完成胶囊。两段完全分离，间隙固定
  /// 不随进度变化，右端就是轨道本身的圆角收尾。
  ///
  /// 必须显式给 `width: double.infinity`：`CustomPaint` 没有 child 时自身宽度
  /// 是 `Size.zero`，放进 `crossAxisAlignment.start` 的 Column 会被压成 0 宽，
  /// 看上去就像进度条消失了。
  Widget _bar(
    ColorScheme cs,
    double ratio, {
    double height = 6,
    double? expectedRatio,
  }) {
    final value = ratio.isNaN ? 0.0 : ratio.clamp(0.0, 1.0);
    final exp = expectedRatio == null || expectedRatio.isNaN
        ? 0.0
        : expectedRatio.clamp(0.0, 1.0);
    return SizedBox(
      width: double.infinity,
      height: height,
      child: CustomPaint(
        painter: _PillBarPainter(
          // 总/模块进度条也压一档饱和度，避免整页被高亮主色刷满。
          ratio: value,
          fill: value >= 1
              ? AppTheme.success.withValues(alpha: .78)
              : cs.primary.withValues(alpha: .82),
          expectedRatio: exp,
          expectedFill: cs.primary.withValues(alpha: .42),
          showRest: _restEnabled,
        ),
      ),
    );
  }

  /// 子项级小进度条：220 宽、4 高，紧跟在“已修 x 分，要求修读 y 分”下方，
  /// 右端与所有子项在同一列收尾；比总进度条细一档，不抢注意力。
  Widget _itemBar(ColorScheme cs, ItemProgress item, {double expectedAdd = 0}) {
    final value = item.ratio.isNaN ? 0.0 : item.ratio.clamp(0.0, 1.0);
    final exp = (expectedAdd > 0 && item.required > 0)
        ? ((item.earned + expectedAdd) / item.required).clamp(0.0, 1.0)
        : 0.0;
    // 低饱和：完成用柔和的绿，未完成用主色降透明度，避免子项比标题更亮。
    final fill = item.satisfied
        ? AppTheme.success.withValues(alpha: .62)
        : cs.primary.withValues(alpha: .55);
    return SizedBox(
      width: 220,
      height: 4,
      child: CustomPaint(
        painter: _PillBarPainter(
          ratio: value,
          fill: fill,
          expectedRatio: exp,
          expectedFill: cs.primary.withValues(alpha: .36),
          showRest: _restEnabled,
        ),
      ),
    );
  }

  /// Flag-1099：是否绘制未完成段（低透明度主色）。关闭后只留已完成段。
  bool get _restEnabled =>
      FeatureGateService.instance.isEnabled(FeatureGateService.flag1099DashBar);

  double _sumCredits(List<GradeCourse> courses) {
    var sum = 0.0;
    for (final c in courses) {
      sum += courseCredits(c);
    }
    return sum;
  }

  /// 成绩展示：`97分，4.0`（加权分数 + 单课绩点）。
  ///
  /// 绩点只能由 `jd / xf` 得出——`zcjname1` 在数字成绩时与 `zcj` 相同，
  /// 直接拼会得到“88 88”这种重复读数。两级制课程按等级原样显示。
  String _scoreLabel(GradeCourse course) {
    final grade = course.zcjname1.trim();
    if (grade == 'P' || grade == 'F' || grade == '通过' || grade == '不通过') {
      return grade;
    }
    final score = double.tryParse(course.zcj);
    if (score == null || score <= 0) return '不计成绩';
    final gpa = _courseGpa(course);
    return gpa == null ? '${_fmt(score)}分' : '${_fmt(score)}分，$gpa';
  }

  /// 单课绩点 = jd / xf，保留一位小数。
  String? _courseGpa(GradeCourse course) {
    final jd = double.tryParse(course.jd);
    final xf = double.tryParse(course.xf);
    if (jd == null || xf == null || xf == 0) return null;
    return (jd / xf).toStringAsFixed(1);
  }

  /// 子项学分展示：超额课程要明确保留，避免把兴趣多修或待改类课程误说成
  /// “没有修过”。但模块进度仍只按本项上限计算。
  String _itemLabel(ItemProgress item) {
    if (item.zeroCreditUnverified) return '修读要求待核验';
    if (item.required <= 0) return '已修 ${_fmt(item.earned)} 分';
    if (item.excessCredits > 0) {
      return '当前实际修读${_fmt(item.earned)}分，要求修读${_fmt(item.required)}分，超出了${_fmt(item.excessCredits)}分。';
    }
    return '已修 ${_fmt(item.countedCredits)} 分，要求修读 ${_fmt(item.required)} 分';
  }

  String _fmt(double value) {
    if (value == value.roundToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(1);
  }
}

/// 进度条画笔：Material 3 Expressive 胶囊样式。
///
/// 两个元素：已完成胶囊、未完成胶囊。两段之间留固定间隙，圆角半径恒为高度
/// 的一半，整条轨道铺满可用宽度。不画渐变、描边或阴影。
class _PillBarPainter extends CustomPainter {
  const _PillBarPainter({
    required this.ratio,
    required this.fill,
    this.expectedRatio = 0.0,
    this.expectedFill,
    this.showRest = true,
  });

  final double ratio;
  final Color fill;
  final double expectedRatio;
  final Color? expectedFill;

  /// Flag-1099：未完成段是否绘制。
  final bool showRest;

  /// 两段之间的固定间隙，按高度的 0.6 倍取，保证任何进度下间距一致。
  static const double _gapFactor = .6;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    if (h <= 0 || size.width <= 0) return;
    final value = ratio.isNaN ? 0.0 : ratio.clamp(0.0, 1.0);
    final exp = expectedRatio.isNaN ? 0.0 : expectedRatio.clamp(0.0, 1.0);
    final r = h / 2;

    // 轨道铺满整个宽度，两段之间保留一个按高度换算的固定间隙。
    final gap = h * _gapFactor;
    final usable = (size.width - gap).clamp(0.0, size.width);

    // 满进度：未完成段消失，已完成段铺满整条轨道，
    // 不在末端留下一小截孤立圆角；间隙只在有未完成段时出现。
    final full = value >= 1;
    final doneW = full ? size.width : usable * value;
    final restW = full ? 0.0 : usable - doneW;

    // 已完成段：值为 0 时不画，避免留下一个圆角小疙瘩。
    if (doneW > .5) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, doneW, h),
          Radius.circular(doneW < h ? doneW / 2 : r),
        ),
        Paint()..color = fill,
      );
    }

    // 预计段（在修课程浅色区分，绝不计入已获段）。
    final hasForecast = !full && exp > value && expectedFill != null;
    if (hasForecast) {
      final expTotalW = exp >= 1 ? size.width : usable * exp;
      final expStart = doneW > .5 ? doneW + gap : 0.0;
      final expW = (expTotalW - expStart).clamp(0.0, size.width - expStart);
      if (expW > .5) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(expStart, 0, expW, h),
            Radius.circular(expW < h ? expW / 2 : r),
          ),
          Paint()..color = expectedFill!,
        );
      }
      final afterExp = expStart + expW + gap;
      final tailW = (size.width - afterExp).clamp(0.0, size.width);
      if (showRest && tailW > .5) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(afterExp, 0, tailW, h),
            Radius.circular(tailW < h ? tailW / 2 : r),
          ),
          Paint()..color = fill.withValues(alpha: .16),
        );
      }
      return;
    }

    // 未完成段：同一主色的低透明度版本，满进度时不画。
    if (showRest && restW > .5) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(doneW + gap, 0, restW, h),
          Radius.circular(restW < h ? restW / 2 : r),
        ),
        Paint()..color = fill.withValues(alpha: .16),
      );
    }
  }

  @override
  bool shouldRepaint(_PillBarPainter old) =>
      old.ratio != ratio ||
      old.fill != fill ||
      old.expectedRatio != expectedRatio ||
      old.expectedFill != expectedFill ||
      old.showRest != showRest;
}

/// 鼠标进入时才把 hover 状态传给子树的包装：用于“课程行 hover 出动作”。
///
/// 只负责转发 hover，不加背景、不占额外空间，行高保持原样。
class _HoverReveal extends StatefulWidget {
  const _HoverReveal({required this.builder});

  final Widget Function(bool hovered) builder;

  @override
  State<_HoverReveal> createState() => _HoverRevealState();
}

class _HoverRevealState extends State<_HoverReveal> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: widget.builder(_hovered),
    );
  }
}

/// 归类动作按钮：界面上只出符号（↑ × - 勾），含义全部收进 tooltip。
///
/// 尺寸固定 22×22、符号 14，保证一排按钮基线一致、行高不跳。
class _SymbolAction extends StatefulWidget {
  const _SymbolAction({required this.icon, this.tooltip, this.onTap});

  final IconData icon;

  /// 为空时不再套一层 Tooltip（外层 PopupMenuButton 已经带了一个）。
  final String? tooltip;

  /// 为空时只作视觉占位（点击由外层 PopupMenuButton 之类的父节点接管）。
  final VoidCallback? onTap;

  @override
  State<_SymbolAction> createState() => _SymbolActionState();
}

class _SymbolActionState extends State<_SymbolAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final body = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: _hovered
                ? cs.onSurface.withValues(alpha: .08)
                : Colors.transparent,
            borderRadius: AppShape.inner,
          ),
          child: Icon(
            widget.icon,
            size: 14,
            color: cs.onSurface.withValues(alpha: _hovered ? .82 : .5),
          ),
        ),
      ),
    );
    final tip = widget.tooltip;
    if (tip == null) return body;
    return Tooltip(
      message: tip,
      waitDuration: const Duration(milliseconds: 600),
      child: body,
    );
  }
}
