import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/service/update_service.dart';

Map<String, dynamic> _release(String tag, List<String> assetNames) => {
  'tag_name': tag,
  'body': 'notes for $tag',
  'prerelease': false,
  'draft': false,
  'assets': [
    for (final name in assetNames)
      {
        'name': name,
        'browser_download_url':
            'https://example.com/releases/download/$tag/$name',
        'size': 1024,
      },
  ],
};

void main() {
  setUp(() {
    UpdateService.updateFound.value = null;
    UpdateService.preReleaseFound.value = null;
    UpdateService.updateAvailable.value = false;
    UpdateService.primaryLatestLoaderOverride = () async => null;
    UpdateService.githubReleasesLoaderOverride = () async => const [];
  });

  tearDown(() {
    UpdateService.platformOverride = null;
    UpdateService.currentVersionOverride = null;
    UpdateService.primaryLatestLoaderOverride = null;
    UpdateService.cnbReleasesLoaderOverride = null;
    UpdateService.githubReleasesLoaderOverride = null;
  });

  test('pickPlatformAssetFor 精确识别 5 个平台及优先级', () {
    const assets = [
      ReleaseAsset(name: 'GradeMonitor-1.0.0.apk', url: 'u1', size: 1),
      ReleaseAsset(name: 'GradeMonitor-1.0.0.ipa', url: 'u2', size: 1),
      ReleaseAsset(name: 'GradeMonitor-1.0.0-macOS.dmg', url: 'u3', size: 1),
      ReleaseAsset(name: 'GradeMonitor-1.0.0-macOS.zip', url: 'u4', size: 1),
      ReleaseAsset(
        name: 'GradeMonitor-1.0.0-Windows-arm64.zip',
        url: 'u5',
        size: 1,
      ),
      ReleaseAsset(
        name: 'GradeMonitor-1.0.0-Windows-x64.zip',
        url: 'u6',
        size: 1,
      ),
      ReleaseAsset(
        name: 'GradeMonitor-1.0.0-Linux.AppImage',
        url: 'u7',
        size: 1,
      ),
    ];

    expect(
      UpdateService.pickPlatformAssetFor(assets, platform: 'android')?.name,
      'GradeMonitor-1.0.0.apk',
    );
    expect(
      UpdateService.pickPlatformAssetFor(assets, platform: 'ios')?.name,
      'GradeMonitor-1.0.0.ipa',
    );
    expect(
      UpdateService.pickPlatformAssetFor(assets, platform: 'macos')?.name,
      'GradeMonitor-1.0.0-macOS.zip',
    );
    expect(
      UpdateService.pickPlatformAssetFor(assets, platform: 'windows')?.name,
      'GradeMonitor-1.0.0-Windows-x64.zip',
    );
    expect(
      UpdateService.pickPlatformAssetFor(assets, platform: 'linux')?.name,
      'GradeMonitor-1.0.0-Linux.AppImage',
    );
  });

  test('新版本仅提供 Android 包时，桌面端与 iOS 不弹更新', () async {
    UpdateService.cnbReleasesLoaderOverride = () async => [
      _release('v111.0.1.168', ['GradeMonitor-111.0.1.168.apk']),
    ];
    UpdateService.currentVersionOverride = '111.0.1.167';

    for (final p in ['macos', 'windows', 'linux', 'ios']) {
      UpdateService.platformOverride = p;
      UpdateService.updateFound.value = null;
      final res = await UpdateService().checkForUpdate(silent: true);
      expect(res.ok, isTrue, reason: 'platform=$p');
      expect(res.hasUpdate, isFalse, reason: 'platform=$p');
      expect(UpdateService.updateFound.value, isNull, reason: 'platform=$p');
      expect(
        UpdateService.preReleaseFound.value,
        isNull,
        reason: 'platform=$p',
      );
    }

    UpdateService.platformOverride = 'android';
    final androidRes = await UpdateService().checkForUpdate(silent: true);
    expect(androidRes.ok, isTrue);
    expect(androidRes.hasUpdate, isTrue);
    expect(androidRes.latestVersion, '111.0.1.168');
    expect(UpdateService.updateFound.value?.latestVersion, '111.0.1.168');
  });

  test('混合发布记录：自动跳过缺本平台包的最新版，匹配最新含本平台包的版本', () async {
    UpdateService.cnbReleasesLoaderOverride = () async => [
      _release('v111.0.1.168', ['GradeMonitor-111.0.1.168.apk']),
      _release('v111.0.1.167', [
        'GradeMonitor-111.0.1.167.apk',
        'GradeMonitor-111.0.1.167-macOS.zip',
        'GradeMonitor-111.0.1.167-Windows-x64.zip',
      ]),
    ];

    // macOS 已在 167 -> 不弹更新（忽略仅含 Android 包的 168）
    UpdateService.platformOverride = 'macos';
    UpdateService.currentVersionOverride = '111.0.1.167';
    var res = await UpdateService().checkForUpdate(silent: true);
    expect(res.ok, isTrue);
    expect(res.hasUpdate, isFalse);
    expect(UpdateService.updateFound.value, isNull);

    // Windows 仍在 165 -> 提示更新到 167（而不是没有 Windows 包的 168）
    UpdateService.platformOverride = 'windows';
    UpdateService.currentVersionOverride = '111.0.1.165';
    res = await UpdateService().checkForUpdate(silent: true);
    expect(res.ok, isTrue);
    expect(res.hasUpdate, isTrue);
    expect(res.latestVersion, '111.0.1.167');
  });
}
