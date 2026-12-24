/// 学业规划的独立状态：在修课程、预计进度与模拟成绩。
///
/// 数据按账号隔离存于独立 JSON 文件（见 [PlanningOverlayStore]），
/// 不读写 gradesProvider / 正式成绩缓存 / 通知状态。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/service/planning/in_progress_service.dart';
import '../backend/service/planning/planning_snapshot.dart';
import '../backend/service/planning/planning_store.dart';
import '../backend/service/timetable/timetable_models.dart';
import '../backend/storage/settings_storage.dart';
import '../views/progress/progress_core.dart';
import '../views/progress/progress_store.dart';
import 'settings_provider.dart';

/// 当前账号的学业规划覆盖数据；账号切换时自动重新加载对应文件。
class PlanningOverlayNotifier extends StateNotifier<PlanningOverlay> {
  PlanningOverlayNotifier(this._ref, {String? directory})
      : _directory = directory,
        super(PlanningOverlay()) {
    _bind();
    _ref.listen<AppSettings>(settingsProvider, (prev, next) {
      final prevAccount = prev?.username.trim() ?? '';
      final nextAccount = next.username.trim();
      if (prevAccount != nextAccount) {
        if (nextAccount.isEmpty && prevAccount.isNotEmpty) {
          // 显式退出登录：清空内存状态，不加载共享 guest 文件。
          _account = '';
          if (!_disposed) state = PlanningOverlay();
        } else {
          _bind();
        }
      }
    });
  }

  final Ref _ref;
  final String? _directory;
  String _account = '';
  bool _disposed = false;

  /// 当前绑定的账号（trim 后）。
  String get account => _account;

  /// 当前账号的独立存储。
  PlanningOverlayStore get store =>
      PlanningOverlayStore(directory: _directory, account: _account);

  String _currentAccount() {
    try {
      final fromProvider = _ref.read(settingsProvider).username.trim();
      if (fromProvider.isNotEmpty) return fromProvider;
    } catch (_) {}
    try {
      return (SettingsStorage.publicSettings()['username'] ?? '').toString().trim();
    } catch (_) {
      return '';
    }
  }

  void _bind() {
    final account = _currentAccount();
    _account = account;
    final loaded = PlanningOverlayStore(
      directory: _directory,
      account: account,
    ).load();
    final overlay = PlanningOverlay(
      courses: [
        for (final c in loaded.courses)
          c.expectedCount ? c : c.copyWith(expectedCount: true),
      ],
    );
    if (!_disposed) state = overlay;
  }

  /// 从磁盘重新读取当前账号的数据（外部改动或账号切换后可用）。
  void reload() => _bind();

  void _commit(PlanningOverlay next) {
    if (_disposed) return;
    state = next;
    // 捕获提交时的账号，避免切换账号过程中把旧账号数据写入新账号文件。
    final store = PlanningOverlayStore(directory: _directory, account: _account);
    unawaited(_persist(next, store));
  }

  Future<void> _persist(PlanningOverlay overlay, PlanningOverlayStore store) async {
    try {
      await store.save(overlay);
    } catch (_) {
      // 独立存储写入失败不向正式数据传播；下一次操作会重试写入。
    }
  }

  /// 新增或替换一门在修课程；给出 [major] 时自动匹配修读要求项。
  void addCourse(
    InProgressCourse course, {
    PlanMajor? major,
    List<CustomRule> rules = const <CustomRule>[],
  }) {
    _commit(major == null
        ? state.upsert(course)
        : InProgressService.addCourse(
            state,
            course,
            major: major,
            rules: rules,
          ));
  }

  void removeCourse(String kth) =>
      _commit(InProgressService.removeCourse(state, kth));

  /// 手动关联到修读要求项；`null` 或非法 key 清除关联（回到自动匹配）。
  void link(String kth, String? requirementKey, {PlanMajor? major}) =>
      _commit(InProgressService.link(state, kth, requirementKey, major: major));

  void clearManualLink(String kth) =>
      _commit(InProgressService.clearManualLink(state, kth));

  void setExpectedCount(String kth, bool expected) =>
      _commit(InProgressService.setExpectedCount(state, kth, expected));

  void setSimulatedGrade(String kth, String grade) =>
      _commit(InProgressService.setSimulatedGrade(state, kth, grade));

  void rematch(
    PlanMajor major, {
    Map<String, String> officialCategoryByName = const <String, String>{},
    List<CustomRule> rules = const <CustomRule>[],
  }) =>
      _commit(
        InProgressService.rematch(
          state,
          major,
          officialCategoryByName: officialCategoryByName,
          rules: rules,
        ),
      );

  /// 从课表导入在修课程（按 kth 字段“同名课程去重”，不覆盖已有模拟/关联）。
  ///
  /// 返回实际新增的数量。推荐调用方自行构造 [InProgressCourse] 调用 [addCourse]，
  /// 本方法保留给批量导入场景。
  int importCourses(
    Iterable<InProgressCourse> courses, {
    PlanMajor? major,
    Map<String, String> officialCategoryByName = const <String, String>{},
    List<CustomRule> rules = const <CustomRule>[],
  }) {
    var next = state;
    var added = 0;
    for (final c in courses) {
      if (next.byKth(c.kth) != null) continue;
      next = major == null
          ? next.upsert(c)
          : InProgressService.addCourse(
              next,
              c,
              major: major,
              officialCategoryByName: officialCategoryByName,
              rules: rules,
            );
      added++;
    }
    if (added > 0) _commit(next);
    return added;
  }

  /// 从课表快照批量导入本学期在修课程（按教学班/课程名去重，跳过已有正式成绩的课程）。
  ///
  /// 教务课表接口不返回课程学分，默认按 2.0 学分预填，用户可在卡片中调整；
  /// 模拟成绩默认预填 `-`（不计入模拟绩点）。
  int importFromTimetable(
    TimetableSnapshot snapshot, {
    Set<String> officialCourseNames = const <String>{},
    Map<String, Set<String>> officialSemestersByName =
        const <String, Set<String>>{},
    Set<String> officialKths = const <String>{},
    Map<String, String> officialCategoryByName = const <String, String>{},
    PlanMajor? major,
    List<CustomRule> rules = const <CustomRule>[],
    double defaultCredit = 2.0,
    String defaultSimulatedGrade = '-',
  }) {
    final semester = snapshot.semesterName.isNotEmpty
        ? snapshot.semesterName.trim()
        : snapshot.semesterId.trim();
    final existingNameSems = <String, Set<String>>{};
    for (final c in state.courses) {
      final n = c.name.trim();
      if (n.isEmpty) continue;
      existingNameSems.putIfAbsent(n, () => <String>{}).add(c.semester.trim());
    }
    final seen = <String>{};
    final candidates = <InProgressCourse>[];
    for (final c in snapshot.courses) {
      if (c.isCancelled) continue;
      final name = c.kcName.trim();
      if (name.isEmpty) continue;
      final kth = c.kkgl004id.trim().isNotEmpty
          ? c.kkgl004id.trim()
          : 'tt-${snapshot.semesterId}-${name.hashCode}';
      final reliable = isReliableOfficialKth(kth);
      final dedupKey = reliable ? 'id:$kth' : 'name:$name|$semester';
      if (!seen.add(dedupKey)) continue;
      if (reliable) {
        if (officialKths.contains(kth)) continue;
      } else {
        final sems = officialSemestersByName[name];
        if (sems != null &&
            (sems.contains(semester) ||
                sems.contains(snapshot.semesterId.trim()))) {
          continue;
        }
      }
      final existingSems = existingNameSems[name];
      if (state.byKth(kth) != null ||
          (!reliable && existingSems != null && existingSems.contains(semester))) {
        continue;
      }
      final parsedCredit = double.tryParse(c.credit.trim());
      final credit =
          (parsedCredit != null && parsedCredit.isFinite && parsedCredit >= 0)
              ? parsedCredit
              : defaultCredit;
      candidates.add(
        InProgressCourse(
          kth: kth,
          name: name,
          credit: credit,
          category: c.courseType.trim(),
          semester: semester,
          simulatedGrade: defaultSimulatedGrade,
        ),
      );
    }
    return importCourses(
      candidates,
      major: major,
      officialCategoryByName: officialCategoryByName,
      rules: rules,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 测试可覆盖：临时目录。
final planningStorageDirectoryProvider = Provider<String?>((ref) => null);

/// 当前账号的学业规划覆盖数据。
final planningOverlayProvider =
    StateNotifierProvider<PlanningOverlayNotifier, PlanningOverlay>((ref) {
  return PlanningOverlayNotifier(
    ref,
    directory: ref.watch(planningStorageDirectoryProvider),
  );
});
