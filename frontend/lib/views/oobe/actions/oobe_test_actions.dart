import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../../../core/theme/app_theme.dart';
import '../models/oobe_models.dart';

/// 固定白名单动作注册表。JSON 只能引用这里声明的动作。
class OobeActionRegistry {
  OobeActionRegistry._();
  static const Set<OobeActionId> registered = {
    OobeActionId.next,
    OobeActionId.previous,
    OobeActionId.skip,
    OobeActionId.finish,
    OobeActionId.close,
    OobeActionId.openFeature,
    OobeActionId.openSettings,
    OobeActionId.openReleaseNotes,
    OobeActionId.selectTheme,
    OobeActionId.setWorkMode,
    OobeActionId.enableReminder,
    OobeActionId.addWidget,
    OobeActionId.requestNotificationPermission,
    OobeActionId.requestBackgroundPermission,
  };

  static bool isRegistered(OobeActionId id) => registered.contains(id);
}

/// 测试会话中的模拟业务能力，不接触任何真实登录、网络、通知或持久化。
class OobeMockBusinessAdapter {
  OobeMockBusinessAdapter(this._session, this._notify);
  final OobeTestSessionState _session;
  final VoidCallback _notify;

  /// 固定的虚构账号；不读取真实账号，也不接收或保存密码。
  static const String mockStudentName = '林知夏';
  static const String mockStudentId = '20260001';
  static const String mockSchool = '示例大学';

  Map<String, Object?> get _values => _session.values;

  void bindControls(Iterable<OobeControlSpec> controls) {
    for (final c in controls) {
      if (_values.containsKey(c.key)) continue;
      _values[c.key] = switch (c.type) {
        'switch' => c.defaultValue is bool ? c.defaultValue as bool : false,
        'permission' => 'not_requested',
        'minutes_input' =>
          c.defaultValue is int ? c.defaultValue as int : (c.min ?? 0),
        'segmented' || 'radio' || 'color' || 'time' =>
          c.defaultValue is String
              ? c.defaultValue as String
              : (c.options.isNotEmpty
                    ? c.options.first.value
                    : (c.type == 'color' ? ThemePreset.rucRed.id : '')),
        'multi' => <String>[],
        _ => c.defaultValue,
      };
    }
    _notify();
  }

  bool switchValue(OobeControlSpec c) => (_values[c.key] as bool?) ?? false;

  void setSwitch(OobeControlSpec c, bool value) {
    _values[c.key] = value;
    _session.notify();
  }

  String stringValue(OobeControlSpec c) => (_values[c.key] ?? '').toString();

  void setString(OobeControlSpec c, String value) {
    _values[c.key] = value;
    _session.notify();
  }

  Set<String> multiValue(OobeControlSpec c) {
    final raw = _values[c.key];
    return raw is Set<String> ? raw : <String>{};
  }

  void toggleMulti(OobeControlSpec c, String value) {
    final next = {...multiValue(c)};
    if (!next.add(value)) next.remove(value);
    _values[c.key] = next;
    _session.notify();
  }

  int minutesValue(OobeControlSpec c) {
    final raw = _values[c.key];
    final fallback = c.defaultValue is int
        ? c.defaultValue as int
        : (c.min ?? 0);
    return raw is int ? raw : fallback;
  }

  bool setMinutes(OobeControlSpec c, int value) {
    final min = c.min ?? 0;
    final max = c.max ?? 1440;
    if (value < min || value > max) return false;
    _values[c.key] = value;
    _session.notify();
    return true;
  }

  /// 权限状态仅作模拟展示，绝不调用系统授权接口。
  String permissionStatus(OobeControlSpec c) =>
      (_values[c.key] ?? 'not_requested').toString();

  void mockGrant(OobeControlSpec c) {
    _values[c.key] = 'granted';
    _session.notify();
  }

  void mockLogin() {
    _session.mockLoggedIn = true;
    _session.mockAccount = mockStudentName;
    _session.mockPrivacyAccepted = true;
    _values['mock_login'] = true;
    _session.notify();
  }

  void mockLogout() {
    _session.mockLoggedIn = false;
    _session.notify();
  }

  /// 仅记录模拟同意；不写入真实协议或欢迎流程状态。
  void setMockPrivacyAccepted(bool value) {
    _session.mockPrivacyAccepted = value;
    _session.notify();
  }

  /// 模拟 “添加到桌面”：只记录测试会话状态。
  void markWidgetAdded() {
    _values['widget_added'] = true;
    _values['widget_state'] = 'added';
    _session.notify();
  }

  bool get widgetAdded => _values['widget_added'] == true;
}

/// 测试会话内的主题覆盖：只影响预览局部 Theme，退出后恢复。
class OobePreviewThemeState extends ChangeNotifier {
  ThemePreset? _preset;
  ThemeMode? _mode;
  bool _disposed = false;

  ThemePreset? get preset => _preset;
  ThemeMode? get mode => _mode;

  void selectPreset(ThemePreset value) {
    _preset = value;
    _safeNotify();
  }

  void selectMode(ThemeMode value) {
    _mode = value;
    _safeNotify();
  }

  void reset() {
    if (_preset == null && _mode == null) return;
    _preset = null;
    _mode = null;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 预览动作执行器：白名单动作在测试模式下一律走内存会话，不调用真实业务。
class OobeTestActionExecutor {
  OobeTestActionExecutor({required this.onNavigationAction});
  final void Function(OobeActionId action) onNavigationAction;

  void execute(OobeActionId action, OobeTestSessionState session) {
    if (!OobeActionRegistry.isRegistered(action)) return;
    switch (action) {
      case OobeActionId.next:
      case OobeActionId.previous:
      case OobeActionId.skip:
      case OobeActionId.finish:
      case OobeActionId.close:
      case OobeActionId.openFeature:
      case OobeActionId.openSettings:
      case OobeActionId.setWorkMode:
        onNavigationAction(action);
      case OobeActionId.openReleaseNotes:
        session.values['show_release_notes'] = true;
        session.notify();
        onNavigationAction(action);
      case OobeActionId.selectTheme:
        // 由主题选择控件直接更新局部状态。
        break;
      case OobeActionId.enableReminder:
        session.values['reminder_enabled'] = true;
        session.values['reminder_state'] = 'enabled';
        session.notify();
        onNavigationAction(action);
      case OobeActionId.addWidget:
        session.values['widget_added'] = true;
        session.values['widget_state'] = 'added';
        session.notify();
      case OobeActionId.requestNotificationPermission:
        session.values['notification_permission'] = 'granted';
        session.values['notification_permission_mock'] = true;
        session.notify();
      case OobeActionId.requestBackgroundPermission:
        session.values['background_permission'] = 'granted';
        session.values['background_permission_mock'] = true;
        session.notify();
    }
  }
}

/// 读取应用真实名称与版本号（PackageInfo），失败时回退到常量，不阻塞预览。
class OobeAppMetadata {
  OobeAppMetadata._();
  static String? _appName;
  static String? _version;

  static Future<void> load() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final name = info.appName.trim();
      _appName = name.isEmpty ? null : name;
      final version = info.version.trim();
      final build = info.buildNumber.trim();
      final hasFourSegments = version.split('.').length >= 4;
      _version = (version.isEmpty)
          ? null
          : ((build.isEmpty || hasFourSegments) ? version : '$version.$build');
    } catch (_) {
      // 保持回退值
    }
  }

  static String get appName =>
      (_appName == null || _appName!.isEmpty) ? 'Grade Monitor' : _appName!;
  static String get version => _version ?? '';

  @visibleForTesting
  static void setForTest({String? appName, String? version}) {
    _appName = appName;
    _version = version;
  }
}
