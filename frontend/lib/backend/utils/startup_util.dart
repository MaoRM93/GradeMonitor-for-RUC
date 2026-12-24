/// 开机自启动管理。
///
/// 1:1 移植自 `backend/utils/startup.py`：
/// - macOS: 使用 AppleScript / System Events 管理登录项
/// - Windows: 读写当前用户注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:path/path.dart' as p;

final AppLogger _logger = AppLogger('backend.utils.startup');

/// 开机自启动管理工具。
class StartupUtil {
  StartupUtil._();

  static const String appName = 'GradeMonitor';

  static const String _winRunKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const String _winRunValue = 'GradeMonitor';

  /// 检查当前平台是否已启用开机自启动。
  static Future<bool> isAutoStartEnabled() async {
    if (Platform.isWindows) {
      return _winIsStartupEnabled();
    }
    if (!Platform.isMacOS) {
      return false;
    }

    final appPath = _getMacAppPath();
    if (!appPath.endsWith('.app')) {
      return false;
    }

    final name = p.basenameWithoutExtension(appPath);
    final script = 'tell application "System Events"\n'
        'set loginItems to name of every login item\n'
        'if loginItems contains "$name" then\n'
        'return "yes"\n'
        'else\n'
        'return "no"\n'
        'end if\n'
        'end tell';

    try {
      final result = await _runOsaScript(
        script,
        timeout: const Duration(seconds: 10),
      );
      return result.exitCode == 0 && result.stdout.trim() == 'yes';
    } catch (e) {
      _logger.debug('检查 macOS 登录项失败: $e');
      return false;
    }
  }

  /// 启用开机自启动。返回是否成功。
  static Future<bool> enableAutoStart({String? appPath}) async {
    if (Platform.isWindows) {
      return _winSetStartup(true, appPath: appPath);
    }
    if (!Platform.isMacOS) {
      _logger.warning('开机自启动仅支持 macOS 与 Windows');
      return false;
    }

    final resolved = _getMacAppPath(explicitPath: appPath);
    if (!resolved.endsWith('.app')) {
      _logger.warning('开机自启动功能仅在打包为 .app 后可用。请先导出应用。');
      return false;
    }

    return _addMacLoginItem(resolved);
  }

  /// 禁用开机自启动。返回是否成功。
  static Future<bool> disableAutoStart() async {
    if (Platform.isWindows) {
      return _winSetStartup(false);
    }
    if (!Platform.isMacOS) {
      _logger.warning('开机自启动仅支持 macOS 与 Windows');
      return false;
    }

    final resolved = _getMacAppPath();
    if (!resolved.endsWith('.app')) {
      _logger.warning('开机自启动功能仅在打包为 .app 后可用。');
      return false;
    }

    return _removeMacLoginItem(resolved);
  }

  /// 将系统开机自启动状态同步为 [enabled]。
  static Future<bool> syncAutoStart(bool enabled) {
    return enabled ? enableAutoStart() : disableAutoStart();
  }

  // ------------------------------------------------------------------ Windows

  static String _getWinExePath({String? explicitPath}) {
    if (explicitPath != null &&
        explicitPath.isNotEmpty &&
        File(explicitPath).existsSync()) {
      return explicitPath;
    }
    final envPath = Platform.environment['GRADEMONITOR_APP_PATH'] ?? '';
    if (envPath.isNotEmpty && File(envPath).existsSync()) {
      return envPath;
    }
    return Platform.resolvedExecutable;
  }

  static Future<bool> _winIsStartupEnabled() async {
    try {
      final result = await Process.run(
        'reg',
        const <String>['query', _winRunKey, '/v', _winRunValue],
      ).timeout(const Duration(seconds: 10));
      return result.exitCode == 0;
    } catch (e) {
      _logger.debug('检查 Windows 注册表自启动失败: $e');
      return false;
    }
  }

  static Future<bool> _winSetStartup(bool enabled, {String? appPath}) async {
    try {
      if (enabled) {
        final exePath = _getWinExePath(explicitPath: appPath);
        if (exePath.isEmpty) {
          _logger.error('无法确定应用可执行文件路径');
          return false;
        }
        // 路径加引号，避免含空格路径无法正确启动；附加 --autostart 以支持静默自启动
        final quoted = '"$exePath" --autostart';
        final result = await Process.run(
          'reg',
          <String>[
            'add',
            _winRunKey,
            '/v',
            _winRunValue,
            '/t',
            'REG_SZ',
            '/d',
            quoted,
            '/f',
          ],
        ).timeout(const Duration(seconds: 10));
        if (result.exitCode != 0) {
          _logger.error('写入 Windows 自启动注册表失败: ${result.stderr}');
          return false;
        }
        return true;
      } else {
        final result = await Process.run(
          'reg',
          const <String>['delete', _winRunKey, '/v', _winRunValue, '/f'],
        ).timeout(const Duration(seconds: 10));
        // 若键不存在（exitCode != 0），先确认是否已不存在
        if (result.exitCode == 0) {
          return true;
        }
        return !(await _winIsStartupEnabled());
      }
    } catch (e) {
      _logger.error('设置 Windows 自启动失败: $e');
      return false;
    }
  }

  // -------------------------------------------------------------------- macOS

  static String _extractDotAppPath(String rawPath) {
    final idx = rawPath.indexOf('.app');
    if (idx < 0) return '';
    return rawPath.substring(0, idx + 4);
  }

  static String _getMacAppPath({String? explicitPath}) {
    // 1. 显式传入的路径
    if (explicitPath != null && explicitPath.contains('.app')) {
      final candidate = _extractDotAppPath(explicitPath);
      if (Directory(candidate).existsSync()) {
        return candidate;
      }
    }

    // 2. 环境变量 GRADEMONITOR_APP_PATH
    final envPath = Platform.environment['GRADEMONITOR_APP_PATH'] ?? '';
    if (envPath.isNotEmpty && envPath.contains('.app')) {
      final candidate = _extractDotAppPath(envPath);
      if (Directory(candidate).existsSync()) {
        return candidate;
      }
    }

    // 3. 当前可执行文件路径（打包为 .app 后位于 *.app/Contents/MacOS/...）
    try {
      final exePath = Platform.resolvedExecutable;
      if (exePath.contains('.app')) {
        final candidate = _extractDotAppPath(exePath);
        if (Directory(candidate).existsSync()) {
          return candidate;
        }
      }
    } catch (_) {}

    // 4. 从环境变量父目录向上探测
    const bundleName = '$appName.app';
    if (envPath.isNotEmpty) {
      var parent = p.dirname(envPath);
      for (var i = 0; i < 5; i++) {
        final candidate = p.join(parent, bundleName);
        if (Directory(candidate).existsSync()) {
          return candidate;
        }
        final next = p.dirname(parent);
        if (next == parent) break;
        parent = next;
      }
    }

    // 5. 常见安装位置
    final home = Platform.environment['HOME'] ?? '';
    final searchPaths = <String>[
      if (home.isNotEmpty) p.join(home, 'Applications', bundleName),
      p.join('/Applications', bundleName),
    ];
    for (final candidate in searchPaths) {
      if (Directory(candidate).existsSync()) {
        return candidate;
      }
    }

    return '';
  }

  static Future<bool> _addMacLoginItem(String appPath) async {
    final name = p.basenameWithoutExtension(appPath);

    // 先尝试删除旧的（避免重复）
    try {
      await _removeMacLoginItem(appPath);
    } catch (_) {}

    final script = 'tell application "System Events"\n'
        'make login item at end with properties '
        '{path:"$appPath", name:"$name", hidden:true}\n'
        'end tell';

    try {
      final result = await _runOsaScript(
        script,
        timeout: const Duration(seconds: 15),
      );
      if (result.exitCode != 0) {
        _logger.error('添加登录项失败: ${result.stderr.trim()}');
        return false;
      }
      return true;
    } catch (e) {
      _logger.error('添加登录项失败: $e');
      return false;
    }
  }

  static Future<bool> _removeMacLoginItem(String appPath) async {
    final name = p.basenameWithoutExtension(appPath);
    final script = 'tell application "System Events"\n'
        'delete (every login item whose name is "$name")\n'
        'end tell';

    try {
      final result = await _runOsaScript(
        script,
        timeout: const Duration(seconds: 15),
      );
      return result.exitCode == 0;
    } catch (e) {
      _logger.warning('删除登录项失败: $e');
      return false;
    }
  }

  static Future<_OsaResult> _runOsaScript(
    String script, {
    required Duration timeout,
  }) async {
    final process = await Process.start('osascript', const <String>['-']);
    process.stdin.write(script);
    await process.stdin.close();

    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();

    final exitCode = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        process.kill();
        throw TimeoutException('osascript 执行超时', timeout);
      },
    );

    return _OsaResult(
      exitCode: exitCode,
      stdout: await stdoutFuture,
      stderr: await stderrFuture,
    );
  }
}

class _OsaResult {
  const _OsaResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}
