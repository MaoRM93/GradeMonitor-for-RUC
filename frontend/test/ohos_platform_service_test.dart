import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/service/ohos_platform_service.dart';
import 'package:grademonitor/core/service/platform_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.grademonitor.app/ohos_platform');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    OhosPlatformService.debugEnabledOverride = true;
    OhosPlatformService.instance.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'init':
              return <String, dynamic>{
                'filesDir': '/data/storage/el2/base/haps/entry/files',
                'cacheDir': '/data/storage/el2/base/haps/entry/cache',
                'deviceType': 'tablet',
              };
            case 'openUrl':
              return true;
            case 'readSecureValue':
              return 'mock-token';
            case 'writeSecureValue':
              return true;
            case 'deleteSecureValue':
              return true;
            case 'updateScheduleWidget':
              return true;
            case 'clearScheduleWidget':
              return true;
            case 'flushSecureWrites':
              return null;
            default:
              return null;
          }
        });
  });

  tearDown(() {
    OhosPlatformService.debugEnabledOverride = null;
    OhosPlatformService.instance.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('isOhosPlatform follows OhosPlatformService.debugEnabledOverride', () {
    expect(isOhosPlatform, isTrue);
    OhosPlatformService.debugEnabledOverride = false;
    expect(isOhosPlatform, isFalse);
  });

  test('init resolves sandbox directories and device type idempotently', () async {
    await OhosPlatformService.instance.init();
    await OhosPlatformService.instance.init();

    expect(OhosPlatformService.instance.isInitialized, isTrue);
    expect(
      OhosPlatformService.instance.appDataDir,
      '/data/storage/el2/base/haps/entry/files',
    );
    expect(
      OhosPlatformService.instance.cacheDir,
      '/data/storage/el2/base/haps/entry/cache',
    );
    expect(OhosPlatformService.instance.deviceType, 'tablet');
    expect(calls.where((c) => c.method == 'init'), hasLength(1));
  });

  test('openUrl allows http/https and rejects unsafe schemes', () async {
    expect(await OhosPlatformService.instance.openUrl('javascript:alert(1)'), isFalse);
    expect(await OhosPlatformService.instance.openUrl('file:///etc/passwd'), isFalse);
    expect(await OhosPlatformService.instance.openUrl('https://example.com'), isTrue);
    expect(calls.where((c) => c.method == 'openUrl'), hasLength(1));
  });

  test('secure storage and schedule widget calls forward cleanly', () async {
    expect(
      await OhosPlatformService.instance.writeSecureValue('k1', 'v1'),
      isTrue,
    );
    expect(
      await OhosPlatformService.instance.readSecureValue('k1'),
      'mock-token',
    );
    expect(
      await OhosPlatformService.instance.deleteSecureValue('k1'),
      isTrue,
    );
    await OhosPlatformService.instance.flushSecureWrites();
    expect(
      await OhosPlatformService.instance.updateScheduleWidgetSnapshot(
        <String, dynamic>{'items': <dynamic>[]},
      ),
      isTrue,
    );
    expect(
      await OhosPlatformService.instance.clearScheduleWidgetSnapshot(),
      isTrue,
    );
  });
}
