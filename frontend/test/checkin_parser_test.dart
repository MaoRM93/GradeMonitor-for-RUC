import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/checkin/checkin_code_parser.dart';

void main() {
  const official = 'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/49924/show';

  group('CheckinCodeParser 官方 URL', () {
    test('标准官方活动 URL 提取 aid', () {
      final r = CheckinCodeParser.parse(official);
      expect(r.kind, CheckinCodeKind.officialUrl);
      expect(r.isOfficial, isTrue);
      expect(r.isRecognized, isTrue);
      expect(r.aid, '49924');
      expect(r.uri.toString(), official);
      expect(r.uri!.scheme, 'https');
      expect(r.uri!.host, 'xwzx.ruc.edu.cn');
    });

    test('带尾斜杠、首尾空白仍识别并规范化为官方地址', () {
      final r = CheckinCodeParser.parse('  https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/123/show/  ');
      expect(r.kind, CheckinCodeKind.officialUrl);
      expect(r.aid, '123');
      expect(r.uri.toString(), 'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/123/show');
    });

    test('官方 /campus/ 路径兼容', () {
      final r = CheckinCodeParser.parse('https://xwzx.ruc.edu.cn/campus/#/activity/partakedetail/7/show');
      expect(r.kind, CheckinCodeKind.officialUrl);
      expect(r.aid, '7');
    });

    test('官方 URL 的查询参数被丢弃，只保留规范地址', () {
      final r = CheckinCodeParser.parse('https://xwzx.ruc.edu.cn/campus?from=qr#/activity/partakedetail/88/show');
      expect(r.kind, CheckinCodeKind.officialUrl);
      expect(r.aid, '88');
      expect(r.uri.toString(), 'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/88/show');
    });
  });

  group('CheckinCodeParser 拒绝', () {
    test('HTTP 被拒绝', () {
      final r = CheckinCodeParser.parse('http://xwzx.ruc.edu.cn/campus#/activity/partakedetail/49924/show');
      expect(r.kind, CheckinCodeKind.unknown);
      expect(r.reason, CheckinCodeReason.insecureScheme);
      expect(r.aid, isNull);
      expect(r.uri, isNull);
    });

    test('javascript / file / data 协议被拒绝', () {
      for (final payload in <String>[
        'javascript:alert(1)',
        'JavaScript:alert(1)',
        '  javascript:window.location=1',
        'file:///etc/passwd',
        'data:text/html,<script>1</script>',
        'vbscript:msgbox(1)',
        'ftp://xwzx.ruc.edu.cn/campus',
      ]) {
        final r = CheckinCodeParser.parse(payload);
        expect(r.kind, CheckinCodeKind.unknown, reason: payload);
        expect(r.reason, CheckinCodeReason.unsupportedScheme, reason: payload);
        expect(r.aid, isNull);
        expect(r.uri, isNull);
        expect(r.isRecognized, isFalse);
      }
    });

    test('非官方域名被拒绝，包括子域、后缀伪装与用户信息伪装', () {
      for (final payload in <String>[
        'https://example.com/campus#/activity/partakedetail/1/show',
        'https://xwzx.ruc.edu.cn.evil.com/campus#/activity/partakedetail/1/show',
        'https://evil-xwzx.ruc.edu.cn/campus#/activity/partakedetail/1/show',
        'https://xwzx.ruc.edu.cn@evil.com/campus#/activity/partakedetail/1/show',
        'https://user:pass@xwzx.ruc.edu.cn/campus#/activity/partakedetail/1/show',
        'https://xwzx.ruc.edu.cn:8443/campus#/activity/partakedetail/1/show',
        'https://other.ruc.edu.cn/campus#/activity/partakedetail/1/show',
      ]) {
        final r = CheckinCodeParser.parse(payload);
        expect(r.kind, CheckinCodeKind.unknown, reason: payload);
        expect(r.aid, isNull, reason: payload);
      }
    });

    test('官方域名下非 campus 路径或非活动路由被拒绝', () {
      for (final payload in <String>[
        'https://xwzx.ruc.edu.cn/',
        'https://xwzx.ruc.edu.cn/campus',
        'https://xwzx.ruc.edu.cn/campus/other#/activity/partakedetail/1/show',
        'https://xwzx.ruc.edu.cn/campus#/activity',
        'https://xwzx.ruc.edu.cn/campus#/activity/detail/123',
        'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/abc/show',
        'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail//show',
        'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/12345/show?x=1',
      ]) {
        final r = CheckinCodeParser.parse(payload);
        expect(r.kind, CheckinCodeKind.unknown, reason: payload);
        expect(r.aid, isNull, reason: payload);
      }
    });

    test('未知文本与空内容不猜测活动', () {
      for (final payload in <String>['', '   ', 'hello world', 'WIFI:T:WPA;S:x;P:y;;', '49924 活动', 'tel:12345678901', 'mbox://group']) {
        final r = CheckinCodeParser.parse(payload);
        expect(r.kind, CheckinCodeKind.unknown, reason: payload);
        expect(r.isRecognized, isFalse, reason: payload);
        expect(r.aid, isNull, reason: payload);
        expect(r.uri, isNull, reason: payload);
      }
      expect(CheckinCodeParser.parse('').reason, CheckinCodeReason.empty);
      expect(CheckinCodeParser.parse('hello world').reason, CheckinCodeReason.unsupportedContent);
    });
  });

  group('CheckinCodeParser 纯数字 aid', () {
    test('纯数字识别为 aid 并规范化官方地址', () {
      final r = CheckinCodeParser.parse(' 49924 ');
      expect(r.kind, CheckinCodeKind.aid);
      expect(r.isOfficial, isFalse);
      expect(r.isRecognized, isTrue);
      expect(r.aid, '49924');
      expect(r.uri.toString(), 'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/49924/show');
    });

    test('过长或非纯数字不识别', () {
      expect(CheckinCodeParser.parse('1234567890123').isRecognized, isFalse);
      expect(CheckinCodeParser.parse('123456789012').aid, '123456789012');
      expect(CheckinCodeParser.parse('049924abc').isRecognized, isFalse);
      expect(CheckinOfficial.activityUri('abc'), isNull);
      expect(CheckinOfficial.activityUri('1/../../x'), isNull);
    });
  });
}
