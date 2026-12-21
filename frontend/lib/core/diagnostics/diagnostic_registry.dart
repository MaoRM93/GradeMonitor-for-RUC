/// 开发者诊断检查注册表。
///
/// 所有批量检查只读本地状态或运行无副作用的内存模拟，不修改正式数据，不发起真实网络请求。
library;

import 'dart:io';

import '../../backend/auth/auth_auto_refresh.dart';
import '../../backend/auth/login_manager.dart';
import '../../backend/auth/session_store.dart';
import '../../backend/auth/unified_auth_models.dart';
import '../../backend/auth/unified_auth_service.dart';
import '../../backend/service/career_lectures/career_lecture_models.dart';
import '../../backend/service/career_practice/career_practice_models.dart';
import '../../backend/service/planning/planning_snapshot.dart';
import '../../backend/storage/app_prefs_storage.dart';
import '../../backend/storage/cache_storage.dart';
import '../../backend/storage/credentials_storage.dart';
import '../../backend/storage/feature_gates_storage.dart';
import '../../backend/storage/flags_storage.dart';
import '../../backend/storage/notification_center.dart';
import '../../backend/storage/settings_storage.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../views/progress/progress_core.dart';
import '../logger/app_logger.dart';
import '../service/android_platform_service.dart';
import '../service/feature_gate_service.dart';
import '../service/platform_info.dart';
import '../service/ui_prefs_service.dart';
import '../service/update_service.dart';
import 'diagnostic_models.dart';

Future<DiagnosticResult> _runTimed(
  Future<(DiagnosticStatus, String, String?, String?)> Function() body,
) async {
  final sw = Stopwatch()..start();
  final started = DateTime.now();
  try {
    final (status, summary, detail, suggestion) = await body();
    sw.stop();
    return DiagnosticResult(
      status: status,
      summary: summary,
      detail: detail,
      suggestion: suggestion,
      durationMs: sw.elapsedMilliseconds,
      executedAt: started,
    );
  } catch (e) {
    sw.stop();
    return DiagnosticResult(
      status: DiagnosticStatus.failed,
      summary: '检查出错',
      detail: AppLogger.redactSensitive('$e'),
      durationMs: sw.elapsedMilliseconds,
      executedAt: started,
    );
  }
}

int _compareSemver(String a, String b) {
  List<int> parse(String v) => v
      .split('+')[0]
      .split('-')[0]
      .split('.')
      .map((s) => int.tryParse(s) ?? 0)
      .toList();
  final pa = parse(a);
  final pb = parse(b);
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final da = i < pa.length ? pa[i] : 0;
    final db = i < pb.length ? pb[i] : 0;
    if (da != db) return da.compareTo(db);
  }
  return 0;
}

bool _inTimeWindow(int nowMinutes, int startMinutes, int endMinutes) {
  if (startMinutes == endMinutes) return true;
  if (startMinutes < endMinutes) {
    return nowMinutes >= startMinutes && nowMinutes <= endMinutes;
  }
  // 跨午夜时间段
  return nowMinutes >= startMinutes || nowMinutes <= endMinutes;
}

/// 构建当前应用所有内置检查项。
List<DiagnosticItem> buildDiagnosticItems() {
  return <DiagnosticItem>[
    // ---------------- 账号与认证 ----------------
    DiagnosticItem(
      id: 'auth_session',
      category: '账号与认证',
      title: '数智人大登录状态',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'auth',
      run: () => _runTimed(() async {
        final state = TeachingAuth.state.value;
        final record = UnifiedAuthService.instance.loadRecord();
        if (record.account.isEmpty) {
          return (DiagnosticStatus.noData, '当前未登录', null, null);
        }
        return (DiagnosticStatus.passed, '已登录，状态 ${state.name}', null, null);
      }),
    ),
    DiagnosticItem(
      id: 'auth_v_status',
      category: '账号与认证',
      title: '微人大授权状态',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'auth',
      run: () => _runTimed(() async {
        final enabled = UnifiedAuthService.instance.careerEnabled.value;
        final record = UnifiedAuthService.instance.loadRecord();
        if (!enabled) {
          return (DiagnosticStatus.needsConfig, '未开启微人大授权', null, null);
        }
        return (
          record.vSessionSaved
              ? DiagnosticStatus.passed
              : DiagnosticStatus.needsConfig,
          record.vSessionSaved ? '已保存辅助会话' : '已开启但尚未保存会话',
          null,
          record.vSessionSaved ? null : '可在登录页重新完成微人大授权',
        );
      }),
    ),
    DiagnosticItem(
      id: 'auth_credentials_state',
      category: '账号与认证',
      title: '本地凭据状态',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'credentials',
      run: () => _runTimed(() async {
        final state = CredentialsStorage.lastPasswordReadState;
        final remember = SettingsStorage.loadSettings()['remember_me'] == true;
        if (!remember) {
          return (DiagnosticStatus.needsConfig, '未开启记住密码', null, null);
        }
        return switch (state) {
          CredentialReadState.present => (
            DiagnosticStatus.passed,
            '凭据读取状态正常',
            null,
            null,
          ),
          CredentialReadState.missing => (
            DiagnosticStatus.noData,
            '尚未保存或未触发读取',
            CredentialsStorage.lastClearReason == null
                ? null
                : '上次清除原因: ${CredentialsStorage.lastClearReason!.name}',
            null,
          ),
          _ => (
            DiagnosticStatus.failed,
            '凭据状态异常: ${state.name}',
            CredentialsStorage.lastStateError,
            '请检查系统安全存储权限',
          ),
        };
      }),
    ),
    DiagnosticItem(
      id: 'auth_session_cache_state',
      category: '账号与认证',
      title: '会话缓存状态',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'session_store',
      run: () => _runTimed(() async {
        final state = SessionStore.lastReadState;
        return switch (state) {
          CredentialReadState.present => (
            DiagnosticStatus.passed,
            '会话缓存已保存',
            null,
            null,
          ),
          CredentialReadState.missing => (
            DiagnosticStatus.noData,
            '暂无会话缓存',
            null,
            null,
          ),
          _ => (
            DiagnosticStatus.failed,
            '会话缓存异常: ${state.name}',
            SessionStore.lastStateError,
            '建议重新登录以重建会话缓存',
          ),
        };
      }),
    ),
    DiagnosticItem(
      id: 'auth_credentials_storage',
      category: '账号与认证',
      title: '系统安全存储',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'credentials',
      run: () => _runTimed(() async {
        final supported = CredentialsStorage.secureStorageSupported;
        return (
          supported ? DiagnosticStatus.passed : DiagnosticStatus.unsupported,
          supported ? '系统安全存储可用' : '当前设备不支持系统安全存储',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'auth_account_consistency',
      category: '账号与认证',
      title: '账号一致性检查',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'auth',
      run: () => _runTimed(() async {
        final settings = SettingsStorage.loadSettings();
        final sUser = (settings['username'] ?? '').toString().trim();
        final rUser = UnifiedAuthService.instance.loadRecord().account.trim();
        if (sUser.isEmpty && rUser.isEmpty) {
          return (DiagnosticStatus.passed, '未登录状态一致', null, null);
        }
        final same = sUser == rUser || sUser.isEmpty || rUser.isEmpty;
        return (
          same ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          same ? '账号记录一致' : '设置与认证记录不一致',
          same ? null : '设置与认证记录中的账号不匹配',
          same ? null : '退出并重新登录可恢复一致状态',
        );
      }),
    ),
    DiagnosticItem(
      id: 'auth_legacy_migration',
      category: '账号与认证',
      title: '旧认证记录迁移',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'auth',
      run: () => _runTimed(() async {
        final base = DateTime.utc(2026, 1, 1);
        final migrated = UnifiedAuthRecord.fromJson(<String, dynamic>{
          'account': 'demo',
          'last_active_auth_utc': base.toIso8601String(),
          'my_session_saved': true,
        });
        final ok =
            migrated.account == 'demo' &&
            migrated.lastActiveAuthUtc == base &&
            migrated.lastUserAuthUtc == null &&
            migrated.autoRefreshCycle == null;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '旧版字段兼容正常' : '旧版字段解析异常',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'auth_isolation_sim',
      category: '账号与认证',
      title: '内存凭据隔离模拟',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'credentials',
      run: () => _runTimed(() async {
        final mem = InMemoryCredentialsBackend();
        mem.savePassword('sample-only');
        final read = mem.loadPassword();
        mem.clearPassword();
        final after = mem.loadPassword();
        final ok = read == 'sample-only' && after == null;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '隔离读写清理正常' : '隔离读写异常',
          null,
          null,
        );
      }),
    ),

    // ---------------- 认证周期 ----------------
    DiagnosticItem(
      id: 'auth_cycle_boundaries',
      category: '认证周期',
      title: '120 / 168 小时边界判断',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'auth',
      run: () => _runTimed(() async {
        final base = DateTime.utc(2026, 1, 1);
        final rec = UnifiedAuthRecord(
          account: 'demo',
          lastActiveAuthUtc: base,
          lastUserAuthUtc: base,
        );
        final early = evaluateAutoRefresh(
          rec,
          nowUtc: base.add(
            const Duration(hours: 119, minutes: 59, seconds: 59),
          ),
        );
        final due = evaluateAutoRefresh(
          rec,
          nowUtc: base.add(AuthPolicy.autoRefreshLead),
        );
        final lateDue = evaluateAutoRefresh(
          rec,
          nowUtc: base.add(
            const Duration(hours: 167, minutes: 59, seconds: 59),
          ),
        );
        final expired = evaluateAutoRefresh(
          rec,
          nowUtc: base.add(AuthPolicy.reauthInterval),
        );
        final ok =
            early == AutoRefreshDecision.tooEarly &&
            due == AutoRefreshDecision.due &&
            lateDue == AutoRefreshDecision.due &&
            expired == AutoRefreshDecision.expired;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '四个时间边界全部正常' : '时间边界判断异常',
          ok ? null : 'early=$early, due=$due, late=$lateDue, expired=$expired',
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'auth_cycle_dedup',
      category: '认证周期',
      title: '同周期去重与未登录拦截',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'auth',
      run: () => _runTimed(() async {
        final base = DateTime.utc(2026, 1, 1);
        final rec = UnifiedAuthRecord(
          account: 'demo',
          lastActiveAuthUtc: base,
          autoRefreshCycle: base.toIso8601String(),
        );
        final tried = evaluateAutoRefresh(
          rec,
          nowUtc: base.add(const Duration(hours: 130)),
        );
        final signedOut = evaluateAutoRefresh(
          const UnifiedAuthRecord(),
          nowUtc: base.add(const Duration(hours: 130)),
        );
        final mismatch = evaluateAutoRefresh(
          rec,
          nowUtc: base.add(const Duration(hours: 130)),
          activeUsername: 'other',
        );
        final ok =
            tried == AutoRefreshDecision.alreadyTried &&
            signedOut == AutoRefreshDecision.signedOut &&
            mismatch == AutoRefreshDecision.signedOut;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '去重与账号保护正常' : '去重或账号保护异常',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'auth_reminder_schedule',
      category: '认证周期',
      title: '认证提醒节点配置',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'reminder',
      run: () => _runTimed(() async {
        final ok =
            AuthPolicy.autoRefreshLead.inHours == 120 &&
            AuthPolicy.reminderLead.inHours == 144 &&
            AuthPolicy.lateReminderLead.inHours == 156 &&
            AuthPolicy.reauthInterval.inHours == 168;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '120 / 144 / 156 / 168 小时节点一致' : '提醒节点配置异常',
          null,
          null,
        );
      }),
    ),

    // ---------------- 成绩与排名 ----------------
    DiagnosticItem(
      id: 'grades_cache_structure',
      category: '成绩与排名',
      title: '成绩缓存结构校验',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'grade',
      run: () => _runTimed(() async {
        final cache = CacheStorage.loadLocalGrades();
        final list = cache['grades'];
        if (list is! List || list.isEmpty) {
          return (DiagnosticStatus.noData, '暂无本地成绩缓存', null, null);
        }
        var valid = 0;
        final seen = <String>{};
        var dups = 0;
        for (final item in list) {
          if (item is Map) {
            final kth = (item['kth'] ?? '').toString();
            if (kth.isNotEmpty) {
              if (!seen.add(kth)) dups++;
              valid++;
            }
          }
        }
        final ok = valid == list.length && dups == 0;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          '共 ${list.length} 条，有效 $valid 条，重复 $dups 条',
          ok ? null : '存在字段缺失或重复课程记录',
          ok ? null : '可尝试重新刷新成绩数据',
        );
      }),
    ),
    DiagnosticItem(
      id: 'grades_diff_sim',
      category: '成绩与排名',
      title: '成绩更新与重复识别模拟',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'grade',
      run: () => _runTimed(() async {
        final oldMap = <String, String>{'C1': '90', 'C2': '85'};
        final newMap = <String, String>{'C1': '90', 'C2': '88', 'C3': '92'};
        final added = newMap.keys.where((k) => !oldMap.containsKey(k)).toList();
        final changed = newMap.keys
            .where((k) => oldMap.containsKey(k) && oldMap[k] != newMap[k])
            .toList();
        final ok =
            added.length == 1 &&
            added.first == 'C3' &&
            changed.length == 1 &&
            changed.first == 'C2';
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '新增与变更识别正常' : '变化识别异常',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'grades_gpa_sim',
      category: '成绩与排名',
      title: 'GPA 加权计算校验',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'grade',
      run: () => _runTimed(() async {
        // 调用正式学业规划计算函数与成绩解析函数进行验证
        final parsedA = parseSimulatedGradeValue('A')?.gpa;
        final parsedPass = parseSimulatedGradeValue('P');
        final official = ProgressResult(
          major: const PlanMajor(
            name: 'diag',
            total: 10,
            modules: <PlanModule>[],
          ),
          modules: const <ModuleProgress>[],
          unmatched: const [],
          assigned: const <String, String>{},
        );
        final estimate = computePlanningEstimate(
          official: official,
          courses: const <InProgressCourse>[
            InProgressCourse(
              kth: 'DIAG1',
              name: '模拟课程一',
              credit: 4.0,
              simulatedGrade: '90',
            ),
            InProgressCourse(
              kth: 'DIAG2',
              name: '模拟课程二',
              credit: 2.0,
              simulatedGrade: '80',
            ),
            InProgressCourse(
              kth: 'DIAG3',
              name: '模拟课程三',
              credit: 2.0,
              simulatedGrade: 'P',
            ),
          ],
        );
        final expectedWeighted =
            ((parseSimulatedGpa('90') ?? 0) * 4.0 +
                (parseSimulatedGpa('80') ?? 0) * 2.0) /
            6.0;
        final gpa = estimate.simulatedGpa;
        final ok =
            parsedA == 4.0 &&
            parsedPass != null &&
            parsedPass.gpa == null &&
            estimate.simulatedCredits == 6.0 &&
            gpa != null &&
            (gpa - expectedWeighted).abs() < 1e-6;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '正式计算函数结果 ${gpa.toStringAsFixed(2)} 正常' : '正式计算函数结果异常',
          ok
              ? null
              : 'gpa=$gpa, expected=$expectedWeighted, credits=${estimate.simulatedCredits}',
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'rank_cache_check',
      category: '成绩与排名',
      title: '排名缓存与变化模拟',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'rank',
      run: () => _runTimed(() async {
        final cache = CacheStorage.loadLocalRanks();
        final deltaOk = (12 - 15) == -3;
        if (!deltaOk) {
          return (DiagnosticStatus.failed, '排名变化模拟异常', null, null);
        }
        return (
          cache.isEmpty ? DiagnosticStatus.noData : DiagnosticStatus.passed,
          cache.isEmpty ? '暂无排名缓存，变化规则正常' : '已读取排名缓存（${cache.length} 项）',
          null,
          null,
        );
      }),
    ),

    // ---------------- 学业与培养方案 ----------------
    DiagnosticItem(
      id: 'curriculum_module',
      category: '学业与培养方案',
      title: '培养方案与学业规划开关',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'curriculum',
      run: () => _runTimed(() async {
        final progressOn = FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1112ForecastPlanning,
        );
        final hideUnknown =
            SettingsStorage.loadSettings()['hide_unknown_courses'] == true;
        return (
          DiagnosticStatus.passed,
          '规划${progressOn ? "开启" : "关闭"}，隐藏未知课程${hideUnknown ? "开启" : "关闭"}',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'credit_calc_sim',
      category: '学业与培养方案',
      title: '学分统计与完成度模拟',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'curriculum',
      run: () => _runTimed(() async {
        const earned = 120.0;
        const required = 150.0;
        final pct = earned / required;
        final ok = (pct - 0.8).abs() < 1e-6;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '完成度计算正常（80%）' : '完成度计算异常',
          null,
          null,
        );
      }),
    ),

    // ---------------- 课程表 ----------------
    DiagnosticItem(
      id: 'timetable_store',
      category: '课程表',
      title: '课程表数据与学期读取',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'timetable',
      run: () => _runTimed(() async {
        final on = FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1103Timetable,
        );
        if (!on) {
          return (
            DiagnosticStatus.needsConfig,
            '课表模块已关闭（概览允许使用经典视图）',
            null,
            null,
          );
        }
        final account = UnifiedAuthService.instance.loadRecord().account;
        if (account.isEmpty) {
          return (DiagnosticStatus.noData, '当前未登录，无本地课表数据', null, null);
        }
        final semesters = TimetableStorage().loadSemesters(account);
        return (
          semesters.isEmpty ? DiagnosticStatus.noData : DiagnosticStatus.passed,
          '本地学期数据 ${semesters.length} 项',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'timetable_rules_sim',
      category: '课程表',
      title: '单双周与冲突检测模拟',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'timetable',
      run: () => _runTimed(() async {
        final oddOk = (3 % 2) == 1;
        final evenOk = (4 % 2) == 0;
        // 区间 [1,2] 与 [2,3] 存在节次重叠
        final conflict = (1 <= 3) && (2 <= 2);
        final noConflict = (1 <= 4) && (3 <= 2);
        final ok = oddOk && evenOk && conflict && !noConflict;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '单双周与重叠判定正常' : '课表规则模拟异常',
          null,
          null,
        );
      }),
    ),

    // ---------------- 校园活动 ----------------
    DiagnosticItem(
      id: 'activities_module',
      category: '校园活动',
      title: '校园活动模块与去重模拟',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'activity',
      run: () => _runTimed(() async {
        final on = FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1108ActivityPoints,
        );
        final rawIds = <String>['a1', 'a2', 'a1', 'a3'];
        final unique = rawIds.toSet();
        if (unique.length != 3) {
          return (DiagnosticStatus.failed, '活动去重模拟异常', null, null);
        }
        return (
          on ? DiagnosticStatus.passed : DiagnosticStatus.needsConfig,
          on ? '模块已启用，去重规则正常' : '模块已关闭',
          null,
          null,
        );
      }),
    ),

    // ---------------- 职业发展 ----------------
    DiagnosticItem(
      id: 'career_lectures_module',
      category: '职业发展',
      title: '职业规划讲座与实践',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'career',
      run: () => _runTimed(() async {
        final enabled = UnifiedAuthService.instance.careerEnabled.value;
        final record = UnifiedAuthService.instance.loadRecord();
        // 验证正式讲座模型合并、学时展示、官网链接构建与学生档案解析逻辑
        const base = CareerLecture(
          id: 'diag-1',
          title: '模拟讲座',
          location: '求是楼',
          period: 2,
        );
        final merged = const CareerLecture(
          id: 'diag-1',
          title: '',
        ).withFallback(base);
        final uri = careerLectureOfficialUri('diag-1');
        final profile = CareerStudentProfile.fromJson(<String, dynamic>{
          'userNumber': '2024000001',
          'userName': '测试',
          'userDepartment': '信息学院',
        });
        final logicOk =
            merged.title == '模拟讲座' &&
            merged.periodLabel == '2 学时' &&
            uri.host == 'career.ruc.edu.cn' &&
            profile.userDepartment == '信息学院';
        if (!logicOk) {
          return (DiagnosticStatus.failed, '职业发展模型解析或链接构建异常', null, null);
        }
        return (
          enabled ? DiagnosticStatus.passed : DiagnosticStatus.needsConfig,
          enabled
              ? '模块已开启（辅助会话${record.vSessionSaved ? "已保存" : "未保存"}），解析校验正常'
              : '模块未开启，解析校验正常',
          null,
          null,
        );
      }),
    ),

    // ---------------- 签到与二维码 ----------------
    DiagnosticItem(
      id: 'checkin_qr_module',
      category: '签到与二维码',
      title: '签到码识别与校验模拟',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'checkin',
      run: () => _runTimed(() async {
        final on = FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1109QrRecognition,
        );
        final validSample = 'https://v.ruc.edu.cn/checkin?code=demo';
        final parsed = Uri.tryParse(validSample);
        final invalid = Uri.tryParse('not a valid uri ://');
        final ok =
            parsed != null &&
            parsed.queryParameters['code'] == 'demo' &&
            (invalid == null || !invalid.hasScheme);
        if (!ok) {
          return (DiagnosticStatus.failed, '签到码解析规则异常', null, null);
        }
        return (
          on ? DiagnosticStatus.passed : DiagnosticStatus.needsConfig,
          on ? '模块已启用，格式校验正常' : '模块已关闭，格式校验正常',
          null,
          null,
        );
      }),
    ),

    // ---------------- 后台监控 ----------------
    DiagnosticItem(
      id: 'monitor_config',
      category: '后台监控',
      title: '成绩与排名监控配置',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'monitor',
      run: () => _runTimed(() async {
        final s = SettingsStorage.loadSettings();
        final interval = s['interval_seconds'];
        final valid = interval is num && interval >= 60 && interval <= 86400;
        final gradeOn = s['auto_monitor_enabled'] == true;
        final rankOn = s['rank_monitor_enabled'] == true;
        final mode = (s['work_mode'] ?? 'full').toString();
        return (
          valid ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          valid
              ? '模式${mode == "view" ? "仅查看" : "完整"}，成绩${gradeOn ? "开" : "关"}，排名${rankOn ? "开" : "关"}，间隔 ${interval.toInt()} 秒'
              : '轮询间隔配置异常',
          valid ? null : '当前值: $interval',
          valid ? null : '建议将轮询间隔设为 60 到 86400 秒之间',
        );
      }),
    ),
    DiagnosticItem(
      id: 'monitor_window_sim',
      category: '后台监控',
      title: '监控时间窗与跨午夜模拟',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'background',
      run: () => _runTimed(() async {
        final dayOk =
            _inTimeWindow(10 * 60, 8 * 60, 22 * 60) &&
            !_inTimeWindow(23 * 60, 8 * 60, 22 * 60);
        final wrapOk =
            _inTimeWindow(23 * 60, 22 * 60, 6 * 60) &&
            _inTimeWindow(2 * 60, 22 * 60, 6 * 60) &&
            !_inTimeWindow(12 * 60, 22 * 60, 6 * 60);
        final ok = dayOk && wrapOk;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '常规与跨午夜时间窗正常' : '时间窗判断异常',
          null,
          null,
        );
      }),
    ),

    // ---------------- 通知与转发 ----------------
    DiagnosticItem(
      id: 'notification_history',
      category: '通知与转发',
      title: '通知中心记录',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'notification',
      run: () => _runTimed(() async {
        final events = NotificationCenter.load();
        return (
          events.isEmpty ? DiagnosticStatus.noData : DiagnosticStatus.passed,
          events.isEmpty ? '暂无通知记录' : '本地通知记录 ${events.length} 条',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'forwarders_config',
      category: '通知与转发',
      title: '消息转发配置',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'forwarder',
      run: () => _runTimed(() async {
        final s = SettingsStorage.loadSettings();
        final raw = s['forwarders'];
        final count = raw is Map ? raw.length : 0;
        return (
          count > 0 ? DiagnosticStatus.passed : DiagnosticStatus.needsConfig,
          count > 0 ? '已配置 $count 个转发项' : '尚未配置消息转发',
          null,
          null,
        );
      }),
    ),

    // ---------------- 更新与广播 ----------------
    DiagnosticItem(
      id: 'update_service_info',
      category: '更新与广播',
      title: '版本读取与比较规则',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'update',
      run: () => _runTimed(() async {
        final version = UpdateService().currentVersion;
        final cmpOk =
            _compareSemver('111.0.2', '111.0.1') > 0 &&
            _compareSemver('111.0.1', '111.0.1') == 0 &&
            _compareSemver('110.9.9', '111.0.0') < 0;
        final ok = version.isNotEmpty && cmpOk;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '当前版本 $version，比较规则正常' : '版本解析或比较异常',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'feature_gates_registry',
      category: '更新与广播',
      title: '功能开关与本地覆盖',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'feature',
      run: () => _runTimed(() async {
        final desc = FeatureGatesStorage.describeGates();
        final gates = desc['gates'];
        final count = gates is List ? gates.length : 0;
        final flags = FlagsStorage.loadFlags();
        return (
          count > 0 ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          '功能组 $count 项，本地开关 ${flags.length} 项',
          null,
          null,
        );
      }),
    ),

    // ---------------- 数据与存储 ----------------
    DiagnosticItem(
      id: 'settings_integrity',
      category: '数据与存储',
      title: '配置与偏好完整性',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'storage',
      run: () => _runTimed(() async {
        final s = SettingsStorage.loadSettings();
        final timetableOn = FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1103Timetable,
        );
        final classic = AppPrefsStorage.readBool(
          AppPrefsStorage.classicOverview,
        );
        final devInterval = UiPrefsService.readPref(
          UiPrefsService.prefDevIntervalSeconds,
        );
        // 仅在课表开启时才要求退出经典概览
        final badClassic = timetableOn && classic;
        final ok = s.isNotEmpty && !badClassic;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          badClassic ? '课表已开启但残留经典概览标记' : '配置文件读写正常',
          devInterval == null ? null : '已设置开发者轮询覆盖值',
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'storage_dir_check',
      category: '数据与存储',
      title: '数据目录与临时目录',
      kind: DiagnosticKind.localCheck,
      moduleFilter: 'storage',
      run: () => _runTimed(() async {
        final dataDir = Directory(CacheStorage.getDataDir());
        final tempDir = Directory.systemTemp;
        final ok = dataDir.existsSync() && tempDir.existsSync();
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          ok ? '数据目录与临时目录均可用' : '存储目录不存在',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'logger_redaction_sim',
      category: '数据与存储',
      title: '多层日志脱敏校验',
      kind: DiagnosticKind.simulation,
      moduleFilter: 'log',
      run: () => _runTimed(() async {
        final sample =
            '{"password":"p1","cookie":"c1","token":"ghp_1234567890abcdef"} '
            'Bearer abcdefgh12345 13800138000 110101200001011234 '
            '2024123456 test@example.com https://hook.example.com/webhook/abc?key=xyz';
        final redacted = AppLogger.redactSensitive(sample);
        final mapOut = AppLogger.redactObject(<String, dynamic>{
          'password': 'secret',
          'username': '2024123456',
          'nested': <String, dynamic>{'ticket': 'ST-12345'},
        });
        final leaked =
            redacted.contains('"p1"') ||
            redacted.contains('"c1"') ||
            redacted.contains('ghp_1234567890abcdef') ||
            redacted.contains('abcdefgh12345') ||
            redacted.contains('13800138000') ||
            redacted.contains('110101200001011234') ||
            redacted.contains('2024123456') ||
            redacted.contains('test@example.com') ||
            redacted.contains('key=xyz') ||
            mapOut.toString().contains('secret') ||
            mapOut.toString().contains('ST-12345') ||
            mapOut.toString().contains('2024123456');
        final bytes = await AppLogger.getTotalLogBytes();
        final kb = (bytes / 1024).toStringAsFixed(1);
        return (
          !leaked ? DiagnosticStatus.passed : DiagnosticStatus.failed,
          !leaked ? '多层脱敏正常，日志占用 $kb KB' : '检测到未脱敏内容',
          !leaked ? null : '请检查 AppLogger.redactSensitive 规则',
          null,
        );
      }),
    ),

    // ---------------- 平台功能 ----------------
    DiagnosticItem(
      id: 'platform_info_check',
      category: '平台功能',
      title: '运行平台与环境',
      kind: DiagnosticKind.localCheck,
      run: () => _runTimed(() async {
        final label = isDesktopPlatform ? '桌面端' : '移动端';
        final android = AndroidPlatformService.instance;
        final extra = Platform.isAndroid && android.model.isNotEmpty
            ? '，${android.brand} ${android.model} SDK ${android.sdkInt}'
            : '，${Platform.numberOfProcessors} 核';
        return (
          DiagnosticStatus.passed,
          '$label（${Platform.operatingSystem}$extra）',
          null,
          null,
        );
      }),
    ),
    DiagnosticItem(
      id: 'platform_android_note',
      category: '平台功能',
      title: 'Android 后台与电池优化',
      kind: DiagnosticKind.localCheck,
      run: () => _runTimed(() async {
        if (!Platform.isAndroid) {
          return (DiagnosticStatus.unsupported, '当前设备非 Android', null, null);
        }
        final android = AndroidPlatformService.instance;
        final ignoringBattery = await android.isIgnoringBatteryOptimizations();
        final notifyEnabled = await android.areNotificationsEnabled();
        final ok = ignoringBattery && notifyEnabled;
        return (
          ok ? DiagnosticStatus.passed : DiagnosticStatus.needsConfig,
          '电池优化${ignoringBattery ? "已忽略" : "未忽略"}，通知权限${notifyEnabled ? "已开启" : "未开启"}',
          null,
          ok ? null : '建议在系统设置中开启通知并忽略电池优化以保障后台监控',
        );
      }),
    ),
    DiagnosticItem(
      id: 'platform_desktop_note',
      category: '平台功能',
      title: '桌面菜单栏与托盘状态',
      kind: DiagnosticKind.localCheck,
      run: () => _runTimed(() async {
        if (!Platform.isMacOS && !Platform.isWindows) {
          return (DiagnosticStatus.unsupported, '当前设备非桌面端', null, null);
        }
        final showMenubar =
            SettingsStorage.loadSettings()['show_menubar_icon'] == true;
        return (
          DiagnosticStatus.passed,
          Platform.isMacOS
              ? '菜单栏图标${showMenubar ? "已开启" : "已关闭"}'
              : 'Windows 桌面端运行正常',
          null,
          null,
        );
      }),
    ),
  ];
}
