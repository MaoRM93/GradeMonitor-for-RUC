import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/checkin/checkin_verifier.dart';

class _FakeGateway implements CheckinGateway {
  _FakeGateway(this.reply);
  final CheckinOfficialConfirmation reply;
  int calls = 0;
  String? lastAid;
  String? lastRawCode;
  bool shouldThrow = false;

  @override
  Future<CheckinOfficialConfirmation> submit({required String aid, required String rawCode}) async {
    calls++;
    lastAid = aid;
    lastRawCode = rawCode;
    if (shouldThrow) throw Exception('offline');
    return reply;
  }
}

void main() {
  final uri = Uri.parse('https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/49924/show');
  final now = DateTime.utc(2026, 12, 17, 10, 0);

  CheckinContext ctx({
    DateTime? at,
    DateTime? activityStart,
    DateTime? activityEnd,
    DateTime? signStart,
    DateTime? signEnd,
    bool? registered,
    bool? alreadySigned,
    bool? sessionValid,
    bool? serverReachable,
    bool? nativeSupported,
  }) =>
      CheckinContext(
        now: at ?? now,
        activityStart: activityStart,
        activityEnd: activityEnd,
        signStart: signStart,
        signEnd: signEnd,
        registered: registered,
        alreadySigned: alreadySigned,
        sessionValid: sessionValid,
        serverReachable: serverReachable,
        nativeSupported: nativeSupported,
      );

  CheckinVerification local(CheckinContext c, {CheckinVerifier? v}) => (v ?? CheckinVerifier()).evaluateLocal(
        officialAid: '49924',
        officialUri: uri,
        context: c,
      );

  test('默认校验器原生签名关闭且未验证', () {
    final v = defaultCheckinVerifier();
    expect(v.nativeWriteVerified, isFalse);
    expect(v.gateway, isNull);
    expect(v.clockSkewTolerance, const Duration(minutes: 2));
  });

  test('已过期：签到截止时间早于当前时间', () {
    final r = local(ctx(signEnd: now.subtract(const Duration(minutes: 5)), registered: true));
    expect(r.status, CheckinStatus.expired);
    expect(r.isSuccess, isFalse);
    expect(r.canOpenOfficialFlow, isFalse);
    expect(r.message, '签到已截止');
  });

  test('已过期：活动结束时间早于当前时间', () {
    final r = local(ctx(activityEnd: now.subtract(const Duration(hours: 1))));
    expect(r.status, CheckinStatus.expired);
    expect(r.message, '活动已过期');
  });

  test('未开始：活动开始时间晚于当前时间', () {
    final r = local(ctx(activityStart: now.add(const Duration(hours: 1))));
    expect(r.status, CheckinStatus.notStarted);
    expect(r.message, '活动尚未开始');
    expect(r.isSuccess, isFalse);
  });

  test('未开始：签到开放时间晚于当前时间', () {
    final r = local(ctx(signStart: now.add(const Duration(minutes: 30))));
    expect(r.status, CheckinStatus.notStarted);
    expect(r.message, '签到尚未开始');
  });

  test('已签到：官方状态显示已签到', () {
    final r = local(ctx(alreadySigned: true));
    expect(r.status, CheckinStatus.signed);
    expect(r.message, '官方记录显示已签到');
    // 已签到不是“官方确认签到成功”，只有 success 才展示成功。
    expect(r.isSuccess, isFalse);
    expect(r.status, isNot(CheckinStatus.success));
  });

  test('未报名', () {
    final r = local(ctx(registered: false));
    expect(r.status, CheckinStatus.notRegistered);
    expect(r.message, '未报名该活动');
    expect(r.isSuccess, isFalse);
  });

  test('登录过期', () {
    final r = local(ctx(sessionValid: false));
    expect(r.status, CheckinStatus.sessionExpired);
    expect(r.message, '登录已过期，请重新登录');
  });

  test('网络异常', () {
    final r = local(ctx(serverReachable: false));
    expect(r.status, CheckinStatus.networkError);
    expect(r.message, '网络异常，无法确认签到状态');
  });

  test('不支持：平台不支持原生签到', () async {
    final v = CheckinVerifier(gateway: _FakeGateway(const CheckinOfficialConfirmation(status: CheckinStatus.success)));
    final r = await v.verify(
      aid: '49924',
      officialUri: uri,
      context: ctx(
        at: now,
        registered: true,
        activityStart: now.subtract(const Duration(hours: 1)),
        activityEnd: now.add(const Duration(hours: 1)),
        signStart: now.subtract(const Duration(minutes: 10)),
        signEnd: now.add(const Duration(hours: 1)),
        nativeSupported: false,
      ),
    );
    expect(r.status, CheckinStatus.unsupported);
    expect(r.message, '当前平台不支持原生签到');
    expect(r.nativeWriteVerified, isFalse);
    expect(r.canOpenOfficialFlow, isTrue);
  });

  test('可签到 ready 但识别不等于签到成功', () async {
    final r = await CheckinVerifier().verify(
      aid: '49924',
      officialUri: uri,
      context: ctx(
        registered: true,
        activityStart: now.subtract(const Duration(hours: 1)),
        activityEnd: now.add(const Duration(hours: 1)),
        signStart: now.subtract(const Duration(minutes: 10)),
        signEnd: now.add(const Duration(hours: 1)),
      ),
    );
    expect(r.status, CheckinStatus.ready);
    expect(r.recognized, isTrue);
    expect(r.isSuccess, isFalse);
    expect(r.nativeWriteExecuted, isFalse);
    expect(r.nativeWriteVerified, isFalse);
    expect(r.canOpenOfficialFlow, isTrue);
    expect(r.officialUri.toString(), uri.toString());
    expect(CheckinVerifier.recognizedMessage, '已识别');
  });

  test('信息不足时未签到 notSigned 且仍允许进入官方流程', () {
    final r = local(ctx());
    expect(r.status, CheckinStatus.notSigned);
    expect(r.canOpenOfficialFlow, isTrue);
    expect(r.isSuccess, isFalse);
  });

  test('活动时间内但未确认报名时为 notSigned', () {
    final r = local(ctx(
      activityStart: now.subtract(const Duration(hours: 1)),
      activityEnd: now.add(const Duration(hours: 1)),
      registered: null,
    ));
    expect(r.status, CheckinStatus.notSigned);
  });

  test('状态优先级：登录过期优先于网络异常与已签到', () {
    expect(
      local(ctx(sessionValid: false, serverReachable: false, alreadySigned: true)).status,
      CheckinStatus.sessionExpired,
    );
    expect(
      local(ctx(serverReachable: false, alreadySigned: true)).status,
      CheckinStatus.networkError,
    );
    expect(
      local(ctx(alreadySigned: true, registered: false, activityEnd: now.subtract(const Duration(days: 1)))).status,
      CheckinStatus.signed,
    );
    expect(
      local(ctx(registered: false, activityEnd: now.subtract(const Duration(days: 1)))).status,
      CheckinStatus.notRegistered,
    );
  });

  group('时钟偏差容差', () {
    test('刚好截止时间稍后但在容差内不误判过期', () {
      final r = local(ctx(signEnd: now.subtract(const Duration(seconds: 30)), registered: true));
      expect(r.status, isNot(CheckinStatus.expired));
    });

    test('超过容差的截止时间判过期', () {
      final r = local(ctx(signEnd: now.subtract(const Duration(minutes: 3)), registered: true));
      expect(r.status, CheckinStatus.expired);
    });

    test('刚好在开始时间之前但在容差内不误判未开始', () {
      final r = local(ctx(signStart: now.add(const Duration(seconds: 45)), registered: true));
      expect(r.status, isNot(CheckinStatus.notStarted));
    });

    test('超过容差的未来开始时间判未开始', () {
      final r = local(ctx(signStart: now.add(const Duration(minutes: 5))));
      expect(r.status, CheckinStatus.notStarted);
    });

    test('可注入自定义容差', () {
      final strict = CheckinVerifier(clockSkewTolerance: Duration.zero);
      final r = local(ctx(signEnd: now.subtract(const Duration(seconds: 1))), v: strict);
      expect(r.status, CheckinStatus.expired);
    });
  });

  group('原生写默认关闭', () {
    final readyCtx = CheckinContext(
      now: DateTime.utc(2026, 12, 17, 10, 0),
      activityStart: DateTime.utc(2026, 12, 17, 9, 0),
      activityEnd: DateTime.utc(2026, 12, 17, 12, 0),
      signStart: DateTime.utc(2026, 12, 17, 9, 30),
      signEnd: DateTime.utc(2026, 12, 17, 11, 30),
      registered: true,
    );

    test('默认关闭：即使 confirm=true 且注入网关也不调用', () async {
      final gw = _FakeGateway(const CheckinOfficialConfirmation(status: CheckinStatus.success, message: '官方已确认签到成功'));
      final v = CheckinVerifier(gateway: gw);
      final r = await v.verify(aid: '49924', officialUri: uri, context: readyCtx, confirm: true);
      expect(gw.calls, 0);
      expect(r.status, CheckinStatus.ready);
      expect(r.isSuccess, isFalse);
      expect(r.nativeWriteExecuted, isFalse);
      expect(r.nativeWriteVerified, isFalse);
    });

    test('开启但未 confirm 不写', () async {
      final gw = _FakeGateway(const CheckinOfficialConfirmation(status: CheckinStatus.success));
      final v = CheckinVerifier(gateway: gw, nativeWriteVerified: true);
      final r = await v.verify(aid: '49924', officialUri: uri, context: readyCtx);
      expect(gw.calls, 0);
      expect(r.status, CheckinStatus.ready);
      expect(r.isSuccess, isFalse);
    });

    test('开启并 confirm 后仅以官方网关返回 success 为成功', () async {
      final gw = _FakeGateway(const CheckinOfficialConfirmation(status: CheckinStatus.success, message: '官方已确认签到成功'));
      final v = CheckinVerifier(gateway: gw, nativeWriteVerified: true);
      final r = await v.verify(aid: '49924', officialUri: uri, context: readyCtx, rawCode: 'code', confirm: true);
      expect(gw.calls, 1);
      expect(gw.lastAid, '49924');
      expect(gw.lastRawCode, 'code');
      expect(r.status, CheckinStatus.success);
      expect(r.isSuccess, isTrue);
      expect(r.nativeWriteExecuted, isTrue);
      expect(r.nativeWriteVerified, isTrue);
      expect(r.message, '官方已确认签到成功');
    });

    test('网关返回非成功状态时不算成功', () async {
      final gw = _FakeGateway(const CheckinOfficialConfirmation(status: CheckinStatus.notRegistered));
      final v = CheckinVerifier(gateway: gw, nativeWriteVerified: true);
      final r = await v.verify(aid: '49924', officialUri: uri, context: readyCtx, confirm: true);
      expect(gw.calls, 1);
      expect(r.status, CheckinStatus.notRegistered);
      expect(r.isSuccess, isFalse);
      expect(r.message, '未报名该活动');
      expect(r.canOpenOfficialFlow, isTrue);
    });

    test('网关抛异常映射为 networkError', () async {
      final gw = _FakeGateway(const CheckinOfficialConfirmation(status: CheckinStatus.success))..shouldThrow = true;
      final v = CheckinVerifier(gateway: gw, nativeWriteVerified: true);
      final r = await v.verify(aid: '49924', officialUri: uri, context: readyCtx, confirm: true);
      expect(r.status, CheckinStatus.networkError);
      expect(r.isSuccess, isFalse);
      expect(r.message, '网络异常，无法确认签到状态');
    });

    test('过期/未报名等状态不触写网关', () async {
      final gw = _FakeGateway(const CheckinOfficialConfirmation(status: CheckinStatus.success));
      final v = CheckinVerifier(gateway: gw, nativeWriteVerified: true);
      final expired = await v.verify(
        aid: '49924',
        officialUri: uri,
        context: CheckinContext(now: now, signEnd: now.subtract(const Duration(hours: 1)), registered: true),
        confirm: true,
      );
      expect(expired.status, CheckinStatus.expired);
      final notReg = await v.verify(aid: '49924', officialUri: uri, context: CheckinContext(now: now, registered: false), confirm: true);
      expect(notReg.status, CheckinStatus.notRegistered);
      expect(gw.calls, 0);
    });
  });

  test('非法 aid 返回 unknown 且不算官方码', () async {
    final r = await CheckinVerifier().verify(aid: 'abc', officialUri: uri, context: CheckinContext(now: now));
    expect(r.status, CheckinStatus.unknown);
    expect(r.recognized, isFalse);
    expect(r.message, '无法确认活动');
  });
}
