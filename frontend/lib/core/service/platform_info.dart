import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import 'android_platform_service.dart';
import 'ohos_platform_service.dart';

/// 平台与响应式布局判定工具。
bool get isOhosPlatform => OhosPlatformService.isSupported;

bool get isDesktopPlatform =>
    Platform.isMacOS || Platform.isWindows || Platform.isLinux;

bool get isMobilePlatform =>
    Platform.isAndroid || Platform.isIOS || isOhosPlatform;

/// 窄屏/竖屏手机判定：窗口宽度小于 720dp 且处于竖屏时启用移动端底部导航布局；
/// 横屏手机、平板与宽屏桌面端均使用左侧导航栏。
bool isCompactLayout(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width < 720 && size.width < size.height;
}

/// 跨平台打开外部链接（Android 走系统 Intent，OHOS 走系统 Want，iOS 走 url_launcher，桌面走系统默认浏览器）。
Future<bool> openExternalUrl(String url) async {
  final target = url.trim();
  if (target.isEmpty) return false;
  final uri = Uri.tryParse(target);
  if (uri == null || !const <String>{'http', 'https'}.contains(uri.scheme)) {
    return false;
  }
  try {
    if (isOhosPlatform) {
      final ok = await OhosPlatformService.instance.openUrl(target);
      if (ok) return true;
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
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
