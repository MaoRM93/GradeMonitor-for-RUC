import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

void main() {
  test('redactSensitive 覆盖 JSON、请求头、令牌、学号、手机号、邮箱、证件号与 Webhook', () {
    const sample =
        '{"password":"secret-p","Cookie":"sid=abc","Token":"ghp_1234567890abcdef"} '
        'Authorization: Bearer my-bearer-token-123456 '
        'Basic dXNlcjpwYXNz '
        'student=2024123456 phone=13800138000 id=110101200001011234 '
        'mail=alice@example.com '
        'https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=supersecret';

    final out = AppLogger.redactSensitive(sample);

    expect(out, isNot(contains('secret-p')));
    expect(out, isNot(contains('sid=abc')));
    expect(out, isNot(contains('ghp_1234567890abcdef')));
    expect(out, isNot(contains('my-bearer-token-123456')));
    expect(out, isNot(contains('dXNlcjpwYXNz')));
    expect(out, isNot(contains('2024123456')));
    expect(out, isNot(contains('13800138000')));
    expect(out, isNot(contains('110101200001011234')));
    expect(out, isNot(contains('alice@example.com')));
    expect(out, isNot(contains('supersecret')));
  });

  test('redactSensitive 不误伤时间戳与版本号', () {
    const sample = '2026-12-21 10:59:21.583 version=111.0.1 build=148';
    expect(AppLogger.redactSensitive(sample), sample);
  });

  test('redactObject 递归脱敏嵌套 Map 与 List', () {
    final redacted = AppLogger.redactObject(<String, dynamic>{
      'password': 'pw',
      'username': '2024123456',
      'nested': <String, dynamic>{
        'ticket': 'ST-99999',
        'items': <Object?>[
          <String, dynamic>{'access_token': 'tok-123'},
        ],
      },
    });
    final text = redacted.toString();
    expect(text, isNot(contains('pw')));
    expect(text, isNot(contains('2024123456')));
    expect(text, isNot(contains('ST-99999')));
    expect(text, isNot(contains('tok-123')));
    expect(text, contains('****3456'));
  });

  test('redactSensitive 覆盖复合 Cookie、含空格非引号敏感值及仅保留学号末四位', () {
    const composite =
        'Cookie: CASTGC=tgt-secret; JSESSIONID=js-secret; theme=dark\n'
        'Set-Cookie: sid=s1; Path=/; HttpOnly\n'
        'password: my secret pass token=abc 123\n'
        'student=2024123456';
    final out = AppLogger.redactSensitive(composite);

    expect(out, isNot(contains('tgt-secret')));
    expect(out, isNot(contains('js-secret')));
    expect(out, isNot(contains('theme=dark')));
    expect(out, isNot(contains('sid=s1')));
    expect(out, isNot(contains('Path=/')));
    expect(out, isNot(contains('HttpOnly')));
    expect(out, isNot(contains('my secret pass')));
    expect(out, isNot(contains('abc 123')));
    expect(out, isNot(contains('2024123456')));
    expect(out, isNot(contains('2024**')));
    expect(out, contains('3456'));
  });
}
