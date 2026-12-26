import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';

/// 七天（168 小时）统一重新认证周期的纯逻辑测试。
///
/// 时间一律通过参数注入（`nowUtc`），不依赖真实时钟，也不触网。
void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_auth_policy_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
  });

  tearDown(() {
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('职业访问确认微会话失效时仅更新当前账号的微状态，教务和七天周期保留', () async {
    final auth = UnifiedAuthService();
    final now = DateTime.utc(2026, 1, 2);
    final original = UnifiedAuthRecord(
      account: 'student',
      mySessionSaved: true,
      careerEnabled: true,
      vSessionSaved: true,
      careerAuthorized: true,
      lastActiveAuthUtc: now.subtract(const Duration(hours: 2)),
    );
    SettingsStorage.updateSettings({'username': original.account});
    auth.saveRecord(original);
    auth.career.onVExpired!('other');
    expect(auth.loadRecord().vSessionSaved, isTrue);
    final expiry = auth.vExpired.first;
    auth.career.onVExpired!(original.account);
    expect(await expiry, original.account);
    final record = auth.loadRecord();
    expect(record.mySessionSaved, isTrue);
    expect(record.vSessionSaved, isFalse);
    expect(record.careerAuthorized, isFalse);
    expect(record.cycleId, original.cycleId);
    expect(UnifiedAuthService.reauthRequired(nowUtc: now), isFalse);
    expect(
      UnifiedAuthService.reauthRequired(nowUtc: original.nextReauthUtc),
      isTrue,
    );
  });

  group('AuthPolicy：168 小时周期边界', () {
    final DateTime login = DateTime.utc(2026, 1, 1, 8, 0);

    test('周期固定为 7 天，下次到期时间等于登录时间 +168h', () {
      expect(AuthPolicy.reauthInterval, const Duration(hours: 168));
      expect(AuthPolicy.reauthInterval, const Duration(days: 7));
      expect(AuthPolicy.nextReauthAt(login), DateTime.utc(2026, 1, 8, 8, 0));
    });

    test('登录后 167:59:59 仍未到期', () {
      final now = AuthPolicy.nextReauthAt(
        login,
      ).subtract(const Duration(seconds: 1));
      expect(AuthPolicy.isReauthDue(login, nowUtc: now), isFalse);
    });

    test('恰好 168 小时即到期（不额外宽限）', () {
      expect(
        AuthPolicy.isReauthDue(login, nowUtc: AuthPolicy.nextReauthAt(login)),
        isTrue,
      );
    });

    test('超过 168 小时必然到期', () {
      expect(
        AuthPolicy.isReauthDue(
          login,
          nowUtc: AuthPolicy.nextReauthAt(login).add(const Duration(days: 3)),
        ),
        isTrue,
      );
    });

    test('没有基准时间视为到期（必须重新认证）', () {
      expect(AuthPolicy.isReauthDue(null), isTrue);
      expect(AuthPolicy.isReauthDue(null, nowUtc: login), isTrue);
    });

    test('本地时区传入也按 UTC 比较，不受时区偏移影响', () {
      final localLogin = login.toLocal();
      expect(
        AuthPolicy.isReauthDue(
          localLogin,
          nowUtc: AuthPolicy.nextReauthAt(
            login,
          ).subtract(const Duration(minutes: 1)),
        ),
        isFalse,
      );
    });
  });

  group('UnifiedAuthRecord：持久化与周期标识', () {
    test('JSON 往返保留全部字段', () {
      final record = UnifiedAuthRecord(
        account: '2024000001',
        passwordsShared: false,
        lastActiveAuthUtc: DateTime.utc(2026, 2, 3, 4, 5, 6),
        mySessionSaved: true,
        careerEnabled: true,
        vSessionSaved: true,
        careerAuthorized: true,
        lastReminderCycle: 'c1',
        lastReminderUtc: DateTime.utc(2026, 2, 9, 1, 0),
        migratedLegacy: true,
        myLoginMode: 'vruc',
      );
      final decoded = UnifiedAuthRecord.fromJsonString(
        jsonEncode(record.toJson()),
      );
      expect(decoded.account, '2024000001');
      expect(decoded.passwordsShared, isFalse);
      expect(decoded.lastActiveAuthUtc, DateTime.utc(2026, 2, 3, 4, 5, 6));
      expect(decoded.mySessionSaved, isTrue);
      expect(decoded.vSessionSaved, isTrue);
      expect(decoded.careerAuthorized, isTrue);
      expect(decoded.lastReminderCycle, 'c1');
      expect(decoded.lastReminderUtc, DateTime.utc(2026, 2, 9, 1, 0));
      expect(decoded.migratedLegacy, isTrue);
      expect(decoded.myLoginMode, 'vruc');
    });

    test('也接受 Map 形态，损坏数据回退为空记录而不抛异常', () {
      expect(
        UnifiedAuthRecord.fromJson(<String, dynamic>{'account': 'x'}).account,
        'x',
      );
      expect(UnifiedAuthRecord.fromJsonString(null).account, '');
      expect(UnifiedAuthRecord.fromJsonString('不是 JSON').account, '');
      expect(UnifiedAuthRecord.fromJsonString(42).account, '');
    });

    test('cycleId 与 nextReauthUtc 由登录时间派生', () {
      final record = UnifiedAuthRecord(
        lastActiveAuthUtc: DateTime.utc(2026, 3, 1, 0, 0),
      );
      expect(record.cycleId, '2026-03-01T00:00:00.000Z');
      expect(record.nextReauthUtc, DateTime.utc(2026, 3, 8, 0, 0));
      expect(const UnifiedAuthRecord().cycleId, isNull);
      expect(const UnifiedAuthRecord().nextReauthUtc, isNull);
    });

    test('copyWith 可以单独清空认证时间与提醒记录', () {
      final record = UnifiedAuthRecord(
        lastActiveAuthUtc: DateTime.utc(2026, 3, 1),
        lastReminderCycle: 'c',
        lastReminderUtc: DateTime.utc(2026, 3, 7),
      );
      final cleared = record.copyWith(
        clearLastActiveAuth: true,
        clearLastReminder: true,
      );
      expect(cleared.lastActiveAuthUtc, isNull);
      expect(cleared.lastReminderCycle, isNull);
      expect(cleared.lastReminderUtc, isNull);
      // 不清空时保持原值。
      expect(record.copyWith(account: 'x').lastActiveAuthUtc, isNotNull);
    });
  });

  group('学号脱敏', () {
    test('遮挡中间六位，露出末两位', () {
      expect(maskAccount('2024000001'), '20******01');
      expect(maskAccount(' 2024000001 '), '20******01');
      expect(maskAccount('12345678'), '******78');
      expect(maskAccount('1234'), '**34');
      expect(maskAccount('123'), '*23');
      expect(maskAccount('12'), '12');
      expect(maskAccount(''), '');
      expect(maskAccount('   '), '');
    });
  });

  group('UnifiedAuthService.reauthRequired：后台任务闸门', () {
    void writeRecord(UnifiedAuthRecord record) {
      SettingsStorage.updateSettings(<String, dynamic>{
        UnifiedAuthService.recordKey: jsonEncode(record.toJson()),
      });
    }

    test('没有记录时不阻断后台任务（升级用户不误停监控）', () {
      expect(UnifiedAuthService.reauthRequired(), isFalse);
    });

    test('有学号但没有认证时间时必须重新登录', () {
      writeRecord(const UnifiedAuthRecord(account: '2024000001'));
      expect(UnifiedAuthService.reauthRequired(), isTrue);
    });

    test('平台会话失效不提前要求统一登录，满 168 小时仍拦截', () {
      for (final my in [false, true]) {
        for (final v in [false, true]) {
          final login = DateTime.utc(2026, 5, 1);
          writeRecord(
            UnifiedAuthRecord(
              account: '2024000001',
              lastActiveAuthUtc: login,
              mySessionSaved: my,
              careerEnabled: true,
              vSessionSaved: v,
              careerAuthorized: false,
            ),
          );
          final due = login.add(const Duration(hours: 168));
          final before = due.subtract(const Duration(seconds: 1));
          expect(UnifiedAuthService.reauthRequired(nowUtc: before), isFalse);
          final view = UnifiedAuthService().snapshot(nowUtc: before);
          expect(view.needsReauth, isFalse);
          expect(view.my.state == PlatformAuthState.authenticated, my);
          expect(view.v.state == PlatformAuthState.authenticated, v);
          expect(UnifiedAuthService.reauthRequired(nowUtc: due), isTrue);
        }
      }
    });

    test('未到 168 小时不阻断，到达后阻断', () {
      final login = DateTime.utc(2026, 5, 1, 0, 0);
      writeRecord(
        UnifiedAuthRecord(
          account: '2024000001',
          lastActiveAuthUtc: login,
          mySessionSaved: true,
          careerEnabled: true,
          vSessionSaved: true,
        ),
      );
      expect(
        UnifiedAuthService.reauthRequired(
          nowUtc: login.add(const Duration(hours: 167)),
        ),
        isFalse,
      );
      expect(
        UnifiedAuthService.reauthRequired(
          nowUtc: login.add(const Duration(hours: 168)),
        ),
        isTrue,
      );
      expect(
        UnifiedAuthService.reauthRequired(
          nowUtc: login.add(const Duration(days: 30)),
        ),
        isTrue,
      );
    });

    test('闸门只读不写：查询到期不会顺延基准时间', () {
      final login = DateTime.utc(2026, 5, 1, 0, 0);
      writeRecord(
        UnifiedAuthRecord(
          account: '2024000001',
          lastActiveAuthUtc: login,
          mySessionSaved: true,
          careerEnabled: true,
          vSessionSaved: true,
        ),
      );
      UnifiedAuthService.reauthRequired(
        nowUtc: login.add(const Duration(hours: 200)),
      );
      final stored = UnifiedAuthService().loadRecord();
      expect(stored.lastActiveAuthUtc, login);
    });
  });

  group('UnifiedAuthService.snapshot：状态派生', () {
    final DateTime login = DateTime.utc(2026, 6, 1, 0, 0);
    late UnifiedAuthService service;

    setUp(() {
      service = UnifiedAuthService();
    });

    test('没有记录时两个平台都是未登录', () {
      final view = service.snapshot(nowUtc: login);
      expect(view.account, '');
      expect(view.my.state, PlatformAuthState.signedOut);
      expect(view.v.state, PlatformAuthState.signedOut);
      expect(view.needsReauth, isFalse);
      expect(view.allAuthenticated, isFalse);
      expect(view.anyAuthenticated, isFalse);
      expect(view.maskedAccount, '');
    });

    test('登录 100 小时后仍可用，168 小时后转为需要重新认证', () {
      service.saveRecord(
        UnifiedAuthRecord(
          account: '2024000001',
          lastActiveAuthUtc: login,
          mySessionSaved: true,
          careerEnabled: true,
          vSessionSaved: true,
        ),
      );
      final fresh = service.snapshot(
        nowUtc: login.add(const Duration(hours: 100)),
      );
      expect(fresh.my.state, PlatformAuthState.authenticated);
      expect(fresh.needsReauth, isFalse);
      expect(fresh.maskedAccount, '20******01');
      expect(fresh.my.nextReauthUtc, DateTime.utc(2026, 6, 8, 0, 0));

      final stale = service.snapshot(
        nowUtc: login.add(const Duration(hours: 168)),
      );
      expect(stale.my.state, PlatformAuthState.reauthRequired);
      expect(stale.needsReauth, isTrue);
      expect(stale.my.state.isUsable, isFalse);
    });

    test('两个平台状态互相独立：微人大有会话不会让数智人大变为已登录', () {
      service.saveRecord(
        UnifiedAuthRecord(
          account: '2024000001',
          careerEnabled: true,
          vSessionSaved: true,
          mySessionSaved: false,
        ),
      );
      final view = service.snapshot(nowUtc: login);
      expect(view.my.state, PlatformAuthState.signedOut);
      expect(view.v.state, PlatformAuthState.authenticated);
      expect(view.anyAuthenticated, isTrue);
      expect(view.allAuthenticated, isFalse);
    });

    test('refresh(probe: false) 只重算状态，不改写基准认证时间', () {
      service.saveRecord(
        UnifiedAuthRecord(
          account: '2024000001',
          lastActiveAuthUtc: login,
          mySessionSaved: true,
        ),
      );
      return service.refresh(probe: false).then((view) {
        expect(view.my.state, isNot(PlatformAuthState.verifying));
        final stored = service.loadRecord();
        expect(stored.lastActiveAuthUtc, login);
      });
    });
  });

  group('UnifiedLoginResult：部分成功语义', () {
    PlatformLoginResult ok(AuthPlatform platform) =>
        PlatformLoginResult.ok(platform);

    PlatformLoginResult failed(AuthPlatform platform) =>
        PlatformLoginResult.failed(
          platform,
          const UnifiedAuthError(UnifiedAuthErrorKind.myPassword),
        );

    test('两个平台都成功时 allOk，且不算部分成功', () {
      final result = UnifiedLoginResult(
        my: ok(AuthPlatform.my),
        v: ok(AuthPlatform.v),
        snapshot: UnifiedAuthSnapshot.empty(),
      );
      expect(result.allOk, isTrue);
      expect(result.anyOk, isTrue);
      expect(result.failures, isEmpty);
      expect(result.toJson()['success'], isTrue);
      expect(result.toJson()['partial'], isFalse);
    });

    test('只有数智人大成功时是部分成功，微人大仍可单独补登录', () {
      final result = UnifiedLoginResult(
        my: ok(AuthPlatform.my),
        v: failed(AuthPlatform.v),
        snapshot: UnifiedAuthSnapshot.empty(),
        credentialWarning: '本机没有可用的系统安全存储，登录凭据未保存（本次登录仍有效）',
      );
      expect(result.allOk, isFalse);
      expect(result.anyOk, isTrue);
      expect(result.failures, hasLength(1));
      final json = result.toJson();
      expect(json['success'], isTrue);
      expect(json['partial'], isTrue);
      expect(json['credential_warning'], contains('安全存储'));
      final myJson = json['my'] as Map<String, dynamic>;
      final vJson = json['v'] as Map<String, dynamic>;
      expect(myJson['ok'], isTrue);
      expect(vJson['ok'], isFalse);
      expect(vJson['error_kind'], 'myPassword');
    });

    test('两个平台都失败时既不是 allOk 也不是 anyOk', () {
      final result = UnifiedLoginResult(
        my: failed(AuthPlatform.my),
        v: failed(AuthPlatform.v),
        snapshot: UnifiedAuthSnapshot.empty(),
      );
      expect(result.allOk, isFalse);
      expect(result.anyOk, isFalse);
      expect(result.failures, hasLength(2));
      expect(result.toJson()['partial'], isFalse);
    });

    test('错误分类：验证码错误要求刷新验证码，密码错误要求重输密码', () {
      expect(UnifiedAuthErrorKind.myCaptcha.needsFreshCaptcha, isTrue);
      expect(UnifiedAuthErrorKind.vCaptcha.needsFreshCaptcha, isTrue);
      expect(UnifiedAuthErrorKind.captchaExpired.needsFreshCaptcha, isTrue);
      expect(UnifiedAuthErrorKind.myPassword.needsFreshCaptcha, isFalse);
      expect(UnifiedAuthErrorKind.myPassword.needsPassword, isTrue);
      expect(UnifiedAuthErrorKind.vPassword.isCredentialFailure, isTrue);
      expect(UnifiedAuthErrorKind.network.isCredentialFailure, isFalse);
      expect(UnifiedAuthErrorKind.network.defaultMessage, contains('网络'));
      expect(UnifiedAuthErrorKind.serverUnavailable.defaultMessage, isNotEmpty);
      expect(UnifiedAuthErrorKind.vCaptcha.defaultMessage, contains('微验证码'));
    });
  });

  group('PlatformAuthState 语义', () {
    test('只有 authenticated 与 authorizationInvalid 视为可用', () {
      expect(PlatformAuthState.authenticated.isUsable, isTrue);
      expect(PlatformAuthState.authorizationInvalid.isUsable, isTrue);
      expect(PlatformAuthState.signedOut.isUsable, isFalse);
      expect(PlatformAuthState.reauthRequired.isUsable, isFalse);
      expect(PlatformAuthState.sessionExpired.isUsable, isFalse);
      expect(PlatformAuthState.networkUnavailable.isUsable, isFalse);
      expect(PlatformAuthState.serverUnavailable.isUsable, isFalse);
      expect(PlatformAuthState.verifying.isUsable, isFalse);
    });

    test('每个状态都有中文文案', () {
      for (final state in PlatformAuthState.values) {
        expect(state.label.trim(), isNotEmpty, reason: state.name);
      }
    });
  });
}
