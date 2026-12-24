import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import 'android_platform_service.dart';

/// 平台与响应式布局判定工具。
bool get isDesktopPlatform =>
    Platform.isMacOS || Platform.isWindows || Platform.isLinux;

bool get isMobilePlatform => Platform.isAndroid || Platform.isIOS;

/// 移动端窄屏判定：Android/iOS 手机或窗口宽度小于 720dp 时启用移动端布局。
bool isCompactLayout(BuildContext context) =>
    isMobilePlatform || MediaQuery.sizeOf(context).width < 720;

/// 跨平台打开外部链接（Android 走系统 Intent，iOS 走 url_launcher，桌面走系统默认浏览器）。
Future<bool> openExternalUrl(String url) async {
  final target = url.trim();
  if (target.isEmpty) return false;
  final uri = Uri.tryParse(target);
  if (uri == null || !const <String>{'http', 'https'}.contains(uri.scheme)) {
    return false;
  }
  try {
    if (Platform.isAndroid) {
      return await AndroidPlatformService.instance.openUrl(target);
    }
    if (Platform.isIOS) {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    if (Platform.isMacOS) {
      await Process.start('open', <String>[target]);
      return true;
    }
    if (Platform.isWindows) {
      await Process.start('cmd', <String>['/c', 'start', '', target]);
      return true;
    }
    await Process.start('xdg-open', <String>[target]);
    return true;
  } catch (_) {
    return false;
  }
}
