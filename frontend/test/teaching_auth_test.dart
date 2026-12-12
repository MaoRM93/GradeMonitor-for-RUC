import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/service/grade_service.dart';

void main() {
  test('相同版本的多个401仅续期一次，迟到的401复用新版本', () async {
    final gate = SessionFlight<int>();
    await gate.run(() async => 1);
    final old = gate.version;
    final pending = Completer<int>();
    var calls = 0;
    Future<int> renew() {
      calls++;
      return pending.future;
    }

    final batch = List.generate(20, (_) => gate.run(renew, rejected: old));
    pending.complete(2);
    expect(await Future.wait(batch), everyElement(2));
    expect(await gate.run(renew, rejected: old), 2);
    expect(calls, 1);
  });
  test('退出和切换账号后旧续期不得覆盖新会话', () async {
    final gate = SessionFlight<String>();
    final old = Completer<String>();
    final future = gate.run(() => old.future);
    gate.reset();
    expect(await gate.run(() async => 'B'), 'B');
    final check = expectLater(future, throwsStateError);
    old.complete('A');
    await check;
    expect(gate.current, 'B');
  });
  test('失败后释放互斥并允许重试', () async {
    final gate = SessionFlight<int>();
    await expectLater(
      gate.run(() async => throw TimeoutException('timeout')),
      throwsA(isA<TimeoutException>()),
    );
    expect(await gate.run(() async => 3), 3);
  });
  test('仅接受当前账号的缓存', () {
    expect(TeachingAuth.owns('A', {'username': 'A'}), isTrue);
    expect(TeachingAuth.owns('B', {'username': 'A'}), isFalse);
    expect(TeachingAuth.owns('A', {}), isFalse);
    expect(TeachingAuth.owns('', {'username': ''}), isFalse);
  });
  test('区分会话失效和普通业务错误', () {
    for (final message in [
      'HTTP 401',
      'security.httpstatu.401.1006',
      "The Claim 'sid' value doesn't match the required one.",
    ]) {
      expect(GradeService.isAuthFailure(message), isTrue);
    }
    for (final message in [
      'HTTP 403',
      'HTTP 503',
      'course 4012',
      'outside campus',
      'TimeoutException',
    ]) {
      expect(GradeService.isAuthFailure(message), isFalse);
    }
  });
}
