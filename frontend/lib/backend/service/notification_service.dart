import 'dart:async';
import 'dart:io';

import 'package:grademonitor/core/logger/app_logger.dart';

import '../storage/cache_storage.dart';
import '../storage/feature_gates_storage.dart';
import '../storage/notification_center.dart';
import '../storage/settings_storage.dart';
import 'forwarder_service.dart';
import 'schedule/schedule_widget_bridge.dart';

/// 后端通知服务：构造通知正文、落盘 recent_change、触发移动端转发，
/// 并通过进程内事件回调（[onEmitEvent]）交由 Flutter 原生通知通道展示。
class BackendNotificationService {
  BackendNotificationService._();

  static final AppLogger _logger = AppLogger('notification_service');

  /// 进程内事件分发钩子：用于把 `{'type': 'show_notification', 'title': ..., 'message': ...}`
  /// 推送给 Flutter 原生通知通道。
  static void Function(Map<String, dynamic> event)? onEmitEvent;

  /// 结构化字段里最多写入的课程条数（仪表板卡片展示上限）
  static const int _structuredCourseLimit = 6;

  /// 取不到值时的占位符
  static const String _missing = '-';

  /// ntfy 科目名截断字数
  static const int _ntfyNameLimit = 5;

  // --------------------------------------------------------------- 字段提取与格式化

  static String _pickValue(Map<String, dynamic> course, String key) {
    final value = course[key];
    if (value == null) return _missing;
    final text = value.toString().trim();
    return text.isEmpty ? _missing : text;
  }

  static String _courseName(Map<String, dynamic> course) {
    final name = _pickValue(course, 'kcname');
    if (name == _missing) {
      return _pickValue(course, 'name');
    }
    return name;
  }

  static double? _toDouble(dynamic value, {required double fallbackIfEmpty}) {
    if (value == null) return fallbackIfEmpty;
    if (value is num) return value.toDouble();
    final str = value.toString().trim();
    if (str.isEmpty) return fallbackIfEmpty;
    return double.tryParse(str);
  }

  /// 单课平均学分绩点：绩点/学分，保留 1 位小数（最高 4.0）
  static String _calcPjxfjd(Map<String, dynamic> course) {
    final jdVal = _toDouble(course['jd'], fallbackIfEmpty: 0);
    final xfVal = _toDouble(course['xf'], fallbackIfEmpty: 1);
    if (jdVal == null || xfVal == null || xfVal <= 0) {
      return 'N/A';
    }
    return (jdVal / xfVal).toStringAsFixed(1);
  }

  /// 绩点的展示值：缺字段或算不出时统一给 '-'，不用 0 兜底。
  static String _gpaDisplay(Map<String, dynamic> course) {
    if (_pickValue(course, 'jd') == _missing) {
      return _missing;
    }
    final gpa = _calcPjxfjd(course);
    return gpa == 'N/A' ? _missing : gpa;
  }

  /// 构造 recent_change.json 的结构化字段（向后兼容：不改动 title/message/at）。
  static Map<String, dynamic> _buildGradesExtra(
    List<Map<String, dynamic>>? courseDetails, {
    String kind = 'grades',
  }) {
    final courses = courseDetails ?? const <Map<String, dynamic>>[];
    final items = <Map<String, dynamic>>[];
    final limit = courses.length < _structuredCourseLimit
        ? courses.length
        : _structuredCourseLimit;

    for (var i = 0; i < limit; i++) {
      final course = courses[i];
      items.add(<String, dynamic>{
        'name': _courseName(course),
        'gpa': _gpaDisplay(course),
        'daily': _pickValue(course, 'cjxm1'),
        'final': _pickValue(course, 'cjxm3'),
        'weighted': _pickValue(course, 'zcj'),
      });
    }

    return <String, dynamic>{
      'kind': kind,
      'courseCount': courses.length,
      'courses': items,
    };
  }

  // --------------------------------------------------------------- ntfy 专用正文

  static String _ntfyName(String name) {
    final text = name.trim();
    if (text.isEmpty) return _missing;
    return String.fromCharCodes(text.runes.take(_ntfyNameLimit));
  }

  static String _ntfyCourseLine(Map<String, dynamic> course) {
    return '${_ntfyName(_courseName(course))}'
        '/绩：${_gpaDisplay(course)}'
        '/平：${_pickValue(course, 'cjxm1')}'
        '/末：${_pickValue(course, 'cjxm3')}'
        '/总：${_pickValue(course, 'zcj')}';
  }

  static String _ntfyGradesBody(
    List<Map<String, dynamic>> courseDetails,
    String bjpm,
    String pm,
  ) {
    final lines = <String>[
      for (final c in courseDetails) _ntfyCourseLine(c),
    ];
    if (lines.isEmpty) return '';
    final rank = '班：$bjpm/年：$pm';
    if (lines.length == 1) {
      return '${lines.first}/$rank';
    }
    return <String>[...lines, rank].join('\n');
  }

  static String _ntfyRankBody(String pjxfjd, String bjpm, String pm) {
    return '绩：$pjxfjd/班：$bjpm/年：$pm';
  }

  // --------------------------------------------------------------- 公共通知接口

  static void sendStartupNotification(
    bool autoMonitorEnabled, {
    String startTime = '08:00',
    String endTime = '22:00',
    int interval = 600,
  }) {
    // Flag-1095：启动通知可远程关闭
    if (!FeatureGatesStorage.gateEnabled('Flag-1095')) {
      return;
    }
    final message = autoMonitorEnabled
        ? '程序将在后台自动按设置监测成绩和排名（监测时段：$startTime-$endTime，间隔：$interval秒）'
        : '程序已启动，将按照您的设置进行后台监测';
    _show('自动查成绩小工具', message, record: false);
  }

  static void sendGradesNotification({
    int newCount = 0,
    int changedCount = 0,
    List<Map<String, dynamic>>? courseDetails,
    bool isSimple = false,
  }) {
    final structured = _buildGradesExtra(courseDetails);
    if (isSimple) {
      _show('您有成绩或排名更新', '', extra: structured);
      return;
    }

    final courses = courseDetails ?? const <Map<String, dynamic>>[];
    if (courses.isEmpty) return;

    var bjpm = 'N/A';
    var pm = 'N/A';
    try {
      final rank = CacheStorage.loadLocalRanks();
      if (rank.isNotEmpty) {
        bjpm = (rank['bjpm'] ?? 'N/A').toString();
        pm = (rank['pm'] ?? 'N/A').toString();
      }
    } catch (_) {}

    Map<String, String> formatCourse(Map<String, dynamic> course) =>
        <String, String>{
          'name': (course['kcname'] ?? '未知课程').toString(),
          'cjxm1': (course['cjxm1'] ?? 'N/A').toString(),
          'cjxm3': (course['cjxm3'] ?? 'N/A').toString(),
          'zcj': (course['zcj'] ?? 'N/A').toString(),
          'pjxfjd': _calcPjxfjd(course),
        };

    if (courses.length == 1) {
      final c = formatCourse(courses.first);
      final title = '${c['name']} 出分了！';
      final lines = <String>[
        '平时分：${c['cjxm1']}；期末分：${c['cjxm3']}；加权分：${c['zcj']}',
        '平均学分绩点：${c['pjxfjd']}；班名：$bjpm；年名：$pm',
      ];
      _show(
        title,
        lines.join('\n'),
        extra: structured,
        ntfyMessage: _ntfyGradesBody(courses, bjpm, pm),
      );
    } else {
      final firstName = (courses.first['kcname'] ?? '未知课程').toString();
      final title = '$firstName 等 ${courses.length} 门 出分了！';
      final lines = <String>[];
      for (final course in courses) {
        final c = formatCourse(course);
        lines.add(
          '${c['name']}：平时${c['cjxm1']} 期末${c['cjxm3']} 加权${c['zcj']} 绩点${c['pjxfjd']}',
        );
      }
      _show(
        title,
        lines.join('\n'),
        extra: structured,
        ntfyMessage: _ntfyGradesBody(courses, bjpm, pm),
      );
    }
  }

  static void sendRankNotification(
    Map<String, dynamic> rankData, {
    List<String>? changeMsgs,
    bool isSimple = false,
  }) {
    final structured = <String, dynamic>{
      'kind': 'rank',
      'courseCount': 0,
      'courses': <Map<String, dynamic>>[],
    };

    if (isSimple) {
      _show('您有成绩或排名更新', '', extra: structured);
      return;
    }

    final pm = (rankData['pm'] ?? 'N/A').toString();
    final bjpm = (rankData['bjpm'] ?? 'N/A').toString();
    final pjxfjd = (rankData['pjxfjd'] ?? 'N/A').toString();
    const title = '您的排名有变化';
    final lines = <String>[
      '平均学分绩点：$pjxfjd',
      '年名：$pm；班名：$bjpm',
    ];
    if (changeMsgs != null && changeMsgs.isNotEmpty) {
      lines.add('--- 变化 ---');
      lines.addAll(changeMsgs.take(3));
    }

    _show(
      title,
      lines.join('\n'),
      extra: structured,
      ntfyMessage: _ntfyRankBody(pjxfjd, bjpm, pm),
    );
  }

  static void sendTestNotification({
    bool isSimple = false,
    List<Map<String, dynamic>>? courseDetails,
  }) {
    if (isSimple) {
      _show('您有成绩或排名更新', '', record: false);
      return;
    }

    var courseName = '高等数学';
    if (courseDetails != null && courseDetails.isNotEmpty) {
      courseName = (courseDetails.first['kcname'] ?? '高等数学').toString();
    }

    final title = '$courseName 出分了！';
    const message = '平时分：90；期末分：82；加权分：85.5\n平均学分绩点：3.7；班名：3；年名：15';

    final sample = (courseDetails != null && courseDetails.isNotEmpty)
        ? courseDetails.first
        : <String, dynamic>{};
    final ntfySample = sample.isNotEmpty
        ? sample
        : <String, dynamic>{
            'kcname': courseName,
            'jd': 4.0,
            'xf': 1.0,
            'cjxm1': 90,
            'cjxm3': 82,
            'zcj': 85.5,
          };

    _show(
      title,
      message,
      record: false,
      ntfyMessage: _ntfyGradesBody(<Map<String, dynamic>>[ntfySample], '3', '15'),
    );
  }

  static String sendNotificationPreview(bool isSimple) {
    if (isSimple) {
      return '标题：您有成绩或排名更新\n内容：（无正文）';
    }
    return '标题：高等数学 出分了！\n'
        '正文：\n'
        '  平时分：90；期末分：82；加权分：85.5\n'
        '  平均学分绩点：3.7；班名：3；年名：15';
  }

  /// 投递日程开始前提醒的本机系统通知（不重复写 recent_change / NotificationCenter / 转发，
  /// 由 ScheduleReminderService 统一按渠道追踪投递状态）。
  static bool sendScheduleReminderNotification({
    required String title,
    required String message,
    int? notificationId,
    String? payload,
  }) {
    var viewOnly = false;
    try {
      viewOnly =
          (SettingsStorage.loadSettings()['work_mode'] ?? 'full') == 'view';
    } catch (_) {
      viewOnly = false;
    }
    if (viewOnly) {
      _logger.debug('工作模式为仅查看，跳过日程系统通知投递: $title');
      return false;
    }
    if (!FeatureGatesStorage.gateEnabled('Flag-1053')) {
      _logger.debug('Flag-1053 已关闭，跳过日程系统通知投递: $title');
      return false;
    }

    final emitter = onEmitEvent;
    if (emitter != null) {
      try {
        emitter(<String, dynamic>{
          'type': 'show_notification',
          'title': title,
          'message': message,
          'kind': 'schedule_reminder',
          'notificationId': ?notificationId,
          'payload': ?payload,
        });
        _logger.info('日程提醒已交由 App 原生通道投递: $title');
        return true;
      } catch (e) {
        _logger.debug('App 原生通道广播失败，尝试兜底投递: $e');
      }
    }

    if (Platform.isMacOS) {
      unawaited(_fallbackMacOsascript(title, message));
      return true;
    }
    if (Platform.isWindows) {
      unawaited(
        _fallbackWindows(
          title,
          message,
          payload: payload,
          authReauth: false,
        ),
      );
      return true;
    }
    return false;
  }

  // --------------------------------------------------------------- 内部投递

  static void _show(
    String title,
    String message, {
    bool record = true,
    Map<String, dynamic>? extra,
    String? ntfyMessage,
  }) {
    var viewOnly = false;
    try {
      viewOnly =
          (SettingsStorage.loadSettings()['work_mode'] ?? 'full') == 'view';
    } catch (_) {
      viewOnly = false;
    }

    if (record && FeatureGatesStorage.gateEnabled('Flag-1072')) {
      try {
        if (CacheStorage.hasActiveAccount ||
            CacheStorage.testDataDirOverride != null) {
          CacheStorage.saveRecentChange(
            title: title,
            message: message,
            extra: extra,
          );
        }
        final kind = (extra?['kind'] ?? 'grades').toString();
        NotificationCenter.add(
          type: kind == 'rank' ? 'rank' : 'grades',
          title: title,
          message: message,
          payload: extra ?? const <String, dynamic>{},
        );
      } catch (e) {
        _logger.debug('记录最近通知失败: $e');
      }

      try {
        ForwarderService.send(title, message, ntfyMessage: ntfyMessage);
      } catch (e) {
        _logger.debug('初始化移动端通知转发失败: $e');
      }
    }

    if (viewOnly) {
      _logger.debug('工作模式为仅查看，跳过系统通知投递: $title');
      return;
    }

    // Flag-1053：系统通知弹出环节可远程静默关闭（不影响 recent_change 与转发）
    if (!FeatureGatesStorage.gateEnabled('Flag-1053')) {
      _logger.debug('Flag-1053 已关闭，跳过系统通知投递: $title');
      return;
    }

    // 优先通过进程内事件回调交由 Flutter 原生通知通道投递
    final emitter = onEmitEvent;
    if (emitter != null) {
      try {
        emitter(<String, dynamic>{
          'type': 'show_notification',
          'title': title,
          'message': message,
          if (extra?['kind'] != null) 'kind': extra!['kind'],
        });
        _logger.info('通知已交由 App 原生通道投递: $title');
        return;
      } catch (e) {
        _logger.debug('App 原生通道广播失败，尝试兜底投递: $e');
      }
    }

    // macOS 兜底：osascript
    if (Platform.isMacOS) {
      unawaited(_fallbackMacOsascript(title, message));
    }
    // Windows 兜底：原生托盘气泡，不可用时退回 PowerShell Toast
    if (Platform.isWindows) {
      final kind = (extra?['kind'] ?? '').toString();
      final isAuth = kind == ScheduleWidgetBridge.authReauthKind;
      unawaited(_fallbackWindows(title, message, authReauth: isAuth));
    }
  }

  /// Windows 兜底：先走原生托盘气泡（schedule_widget 通道），
  /// 通道不可用（后台 Isolate / 原生未注册）时退回 PowerShell Toast。
  static Future<void> _fallbackWindows(
    String title,
    String message, {
    String? payload,
    bool authReauth = false,
  }) async {
    try {
      final effectivePayload = payload ??
          (authReauth ? ScheduleWidgetBridge.authReauthDeepLink : null);
      final delivered = await ScheduleWidgetBridge.instance
          .tryShowSystemNotification(
            title: title,
            body: message,
            payload: effectivePayload,
            authReauth: authReauth,
          );
      if (delivered) {
        _logger.info('Windows 托盘气泡通知已发送: $title');
        return;
      }
      _logger.debug('Windows 原生通知通道不可用，回退 PowerShell Toast');
    } catch (e) {
      // 不打印 payload，避免泄漏深链参数。
      _logger.debug('Windows 原生通知投递失败，回退 PowerShell Toast: $e');
    }
    await _fallbackWindowsToast(title, message);
  }

  /// XML 文本节点转义（Toast 模板要求合法 XML）。
  static String _escapeXml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  /// 兜底：PowerShell + WinRT Toast（AppId 固定 GradeMonitor）。
  static Future<void> _fallbackWindowsToast(
    String title,
    String message,
  ) async {
    if (!Platform.isWindows) return;
    try {
      final trimmedTitle = title.trim();
      final safeTitle = _escapeXml(
        trimmedTitle.isEmpty ? 'GradeMonitor' : trimmedTitle,
      );
      final safeBody = _escapeXml(message.trim());
      final textNodes = StringBuffer('<text>$safeTitle</text>');
      if (safeBody.isNotEmpty) {
        textNodes.write('<text>$safeBody</text>');
      }
      final toastXml =
          '<toast><visual><binding template="ToastGeneric">'
          '$textNodes</binding></visual></toast>';
      final script = <String>[
        r'$ErrorActionPreference = "Stop"',
        '[Windows.UI.Notifications.ToastNotificationManager, '
            'Windows.UI.Notifications, ContentType = WindowsRuntime] '
            '| Out-Null',
        '[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, '
            'ContentType = WindowsRuntime] | Out-Null',
        "\$xmlText = '${toastXml.replaceAll("'", "''")}'",
        r'$xml = New-Object Windows.Data.Xml.Dom.XmlDocument',
        r'$xml.LoadXml($xmlText)',
        r'$toast = New-Object Windows.UI.Notifications.ToastNotification $xml',
        '[Windows.UI.Notifications.ToastNotificationManager]'
            "::CreateToastNotifier('GradeMonitor').Show(\$toast)",
      ].join('\n');

      final result = await Process.run('powershell', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ]).timeout(const Duration(seconds: 5));
      if (result.exitCode == 0) {
        _logger.info('通知已发送（PowerShell Toast 兜底）: $title');
      } else {
        _logger.warning('PowerShell Toast 兜底失败 (exit=${result.exitCode})');
      }
    } catch (e) {
      _logger.error('PowerShell Toast 兜底失败: $title', e);
    }
  }

  static Future<void> _fallbackMacOsascript(
    String title,
    String message,
  ) async {
    try {
      final escapedTitle =
          title.replaceAll('"', '\\"').replaceAll("'", "\\'");
      final escapedMessage =
          message.replaceAll('"', '\\"').replaceAll("'", "\\'");
      final script =
          'display notification "$escapedMessage" with title "$escapedTitle"';
      _logger.info('Executing AppleScript: $script');
      final result = await Process.run('osascript', <String>['-e', script]);
      if (result.exitCode == 0) {
        _logger.info('Notification sent via osascript: $title');
      } else {
        _logger.error(
          'osascript 执行失败 (exit code ${result.exitCode}):\n'
          '  stdout: ${result.stdout}\n'
          '  stderr: ${result.stderr}',
        );
      }
    } catch (e) {
      _logger.error('Failed to send notification via osascript', e);
    }
  }
}
