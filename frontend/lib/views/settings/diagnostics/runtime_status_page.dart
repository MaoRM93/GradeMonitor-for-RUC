/// 开发者诊断：运行状态总览（只读本地状态，不触发网络请求）。
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../../../backend/auth/login_manager.dart';
import '../../../backend/auth/session_store.dart';
import '../../../backend/auth/unified_auth_models.dart';
import '../../../backend/auth/unified_auth_service.dart';
import '../../../backend/storage/cache_storage.dart';
import '../../../backend/storage/credentials_storage.dart';
import '../../../backend/storage/settings_storage.dart';
import '../../../backend/storage/timetable_storage.dart';
import '../../../core/logger/app_logger.dart';
import '../../../core/service/update_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../widgets/secondary_app_bar.dart';
import '../../../widgets/settings/settings_components.dart';

class RuntimeStatusPage extends StatefulWidget {
  const RuntimeStatusPage({super.key});

  @override
  State<RuntimeStatusPage> createState() => _RuntimeStatusPageState();
}

class _RuntimeStatusPageState extends State<RuntimeStatusPage> {
  int _logBytes = 0;
  int _gradesCount = 0;
  int _timetableCount = 0;
  Map<String, dynamic> _settings = const <String, dynamic>{};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final logBytes = await AppLogger.getTotalLogBytes();
    final settings = SettingsStorage.loadSettings();
    final account = UnifiedAuthService.instance.loadRecord().account;
    final gradesCache = CacheStorage.loadLocalGrades();
    final grades = gradesCache['grades'];
    final timetable = account.isEmpty
        ? const <Object>[]
        : TimetableStorage().loadSemesters(account);
    if (!mounted) return;
    setState(() {
      _logBytes = logBytes;
      _settings = settings;
      _gradesCount = grades is List ? grades.length : 0;
      _timetableCount = timetable.length;
      _loading = false;
    });
  }

  String _fmtTime(DateTime? dt) {
    if (dt == null) return '无';
    final l = dt.toLocal();
    String p2(int n) => n.toString().padLeft(2, '0');
    return '${l.year}-${p2(l.month)}-${p2(l.day)} ${p2(l.hour)}:${p2(l.minute)}';
  }

  String _fmtElapsed(DateTime? dt) {
    if (dt == null) return '无';
    final diff = DateTime.now().toUtc().difference(dt.toUtc());
    if (diff.isNegative) return '刚刚';
    final days = diff.inDays;
    final hours = diff.inHours % 24;
    if (days > 0) return '$days 天 $hours 小时';
    return '${diff.inHours} 小时 ${diff.inMinutes % 60} 分钟';
  }

  String _fmtReadState(CredentialReadState state) => switch (state) {
    CredentialReadState.present => '已保存',
    CredentialReadState.missing => '未保存',
    CredentialReadState.unavailable => '安全存储不可用',
    CredentialReadState.tempUnavailable => '暂时不可用',
    CredentialReadState.accessDenied => '访问被拒绝',
    CredentialReadState.readFailed => '读取失败',
    CredentialReadState.corrupted => '数据异常',
  };

  @override
  Widget build(BuildContext context) {
    final record = UnifiedAuthService.instance.loadRecord();
    final myState = TeachingAuth.state.value;
    final lastActive = record.lastActiveAuthUtc;
    final nextRefresh = lastActive == null
        ? null
        : AuthPolicy.autoRefreshDueAt(lastActive);
    final nextReminder = lastActive?.toUtc().add(AuthPolicy.reminderLead);
    final nextReauth = lastActive == null
        ? null
        : AuthPolicy.nextReauthAt(lastActive);
    final interval = _settings['interval_seconds'];
    final workMode = (_settings['work_mode'] ?? 'full').toString();
    final logKb = (_logBytes / 1024).toStringAsFixed(1);

    final safe = MediaQuery.paddingOf(context);
    return Scaffold(
      appBar: SecondaryAppBar(
        title: '运行状态',
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: '刷新',
            onPressed: _loading ? null : _reload,
          ),
        ],
      ),
      extendBodyBehindAppBar: false,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, safe.bottom + 24),
        children: [
          const SettingsSectionTitle(
            title: '认证状态',
            icon: Icons.verified_user_rounded,
          ),
          const SizedBox(height: 10),
          SegmentedSettingsGroup(
            children: [
              _StatusRow(
                '数智人大',
                record.account.isEmpty
                    ? '未登录'
                    : switch (myState) {
                        AuthState.signedOut => '未登录',
                        AuthState.authenticated => '已登录',
                        AuthState.refreshing => '刷新中',
                        AuthState.offline => '离线',
                        AuthState.captchaRequired => '待验证',
                        AuthState.credentialsInvalid => '凭据失效',
                        AuthState.serverMaintenance => '服务维护',
                        AuthState.loginRequired => '需重新登录',
                      },
                valueColor: record.account.isEmpty
                    ? null
                    : myState == AuthState.authenticated
                    ? AppTheme.success
                    : null,
              ),
              _StatusRow(
                '微人大',
                UnifiedAuthService.instance.careerEnabled.value ? '已开启' : '未开启',
              ),
              _StatusRow(
                '本地凭据',
                _fmtReadState(CredentialsStorage.lastPasswordReadState),
                valueColor:
                    CredentialsStorage.lastPasswordReadState ==
                        CredentialReadState.present
                    ? AppTheme.success
                    : AppTheme.error,
              ),
              _StatusRow(
                '会话缓存',
                _fmtReadState(SessionStore.lastReadState),
                valueColor:
                    SessionStore.lastReadState == CredentialReadState.present
                    ? AppTheme.success
                    : AppTheme.error,
              ),
              _StatusRow(
                '安全存储',
                CredentialsStorage.secureStorageSupported ? '可用' : '不可用',
                valueColor: CredentialsStorage.secureStorageSupported
                    ? AppTheme.success
                    : AppTheme.error,
              ),
              _StatusRow(
                '上次状态变化',
                _fmtTime(
                  CredentialsStorage.lastStateChangeUtc ??
                      SessionStore.lastStateChangeUtc,
                ),
              ),
              _StatusRow(
                '最近异常',
                CredentialsStorage.lastStateError ??
                    SessionStore.lastStateError ??
                    '无',
              ),
              _StatusRow('上次主动登录', _fmtTime(record.lastUserAuthUtc)),
              _StatusRow('周期基准时间', _fmtTime(record.lastActiveAuthUtc)),
              _StatusRow('当前周期已过', _fmtElapsed(record.lastActiveAuthUtc)),
              _StatusRow('上次自动刷新', _fmtTime(record.lastAutoRefreshUtc)),
              _StatusRow('上次刷新成功', _fmtTime(record.lastAutoRefreshOkUtc)),
              _StatusRow('下次主动刷新', _fmtTime(nextRefresh)),
              _StatusRow('下次认证提醒', _fmtTime(nextReminder)),
              _StatusRow('到期时间', _fmtTime(nextReauth)),
            ],
          ),
          const SizedBox(height: AppShape.gapSection),
          const SettingsSectionTitle(
            title: '后台运行状态',
            icon: Icons.schedule_rounded,
          ),
          const SizedBox(height: 10),
          SegmentedSettingsGroup(
            children: [
              _StatusRow('工作模式', workMode == 'view' ? '仅查看' : '完整模式'),
              _StatusRow(
                '成绩监控',
                _settings['auto_monitor_enabled'] == true ? '已开启' : '未开启',
              ),
              _StatusRow(
                '排名监控',
                _settings['rank_monitor_enabled'] == true ? '已开启' : '未开启',
              ),
              _StatusRow('轮询间隔', interval == null ? '无' : '$interval 秒'),
            ],
          ),
          const SizedBox(height: AppShape.gapSection),
          const SettingsSectionTitle(
            title: '数据状态',
            icon: Icons.storage_rounded,
          ),
          const SizedBox(height: 10),
          SegmentedSettingsGroup(
            children: [
              _StatusRow('成绩缓存', '$_gradesCount 条'),
              _StatusRow('课表缓存', '$_timetableCount 项'),
              _StatusRow('日志占用', '$logKb KB'),
              _StatusRow('配置状态', _settings.isNotEmpty ? '正常' : '空'),
            ],
          ),
          const SizedBox(height: AppShape.gapSection),
          const SettingsSectionTitle(
            title: '应用信息',
            icon: Icons.info_outline_rounded,
          ),
          const SizedBox(height: 10),
          SegmentedSettingsGroup(
            children: [
              _StatusRow('当前版本', UpdateService().currentVersion),
              _StatusRow('操作系统', Platform.operatingSystem),
              _StatusRow('系统版本', Platform.operatingSystemVersion),
              _StatusRow('详细日志', AppLogger.isVerboseEnabled ? '已开启' : '关闭'),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow(this.label, this.value, {this.valueColor});

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: TextStyle(fontSize: 13.5, color: cs.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: valueColor ?? cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
