import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/views/welcome/agreement_consent.dart';
import 'package:grademonitor/views/welcome/welcome_flow.dart';
import 'package:grademonitor/views/oobe/content/oobe_terms.dart';

void main() {
  setUp(() {
    final temp = Directory.systemTemp.createTempSync('gm147');
    AppPrefsStorage.debugFilePath = '${temp.path}/prefs.json';
    AppPrefsStorage.reload();
    addTearDown(() {
      AppPrefsStorage.debugFilePath = null;
      AppPrefsStorage.reload();
      temp.deleteSync(recursive: true);
    });
  });
  test('146 及更早的安装跨版升级只需接受 147 协议一次', () {
    expect(AgreementConsent.phase(completed: false), 'welcome');
    expect(AgreementConsent.phase(completed: true), 'agreement');
    expect(AgreementConsent.revision, 147);
    expect(AgreementConsent.accept(), isTrue);
    AppPrefsStorage.reload();
    expect(AgreementConsent.phase(completed: true), 'main');
    expect(
      RegExp(r'^## 第', multiLine: true).allMatches(oobeTermsText).length,
      7,
    );
  });
  testWidgets('首次启动从欢迎页进入同一份新协议', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: WelcomeFlow(onCompleted: () {})),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('开始'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('用户使用协议与免责声明'), findsOneWidget);
    expect(find.text('使用协议有更新'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(AgreementConsent.accepted, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('更新只显示协议，10 秒后必须主动勾选并确认', (tester) async {
    var finished = false;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: WelcomeFlow(
              agreementOnly: true,
              onCompleted: () => finished = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('使用协议有更新'), findsOneWidget);
    expect(find.byKey(const ValueKey('welcome_back_btn')), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    expect(find.byType(Checkbox), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(Checkbox), findsOneWidget);
    expect(AgreementConsent.accepted, isFalse);
    await tester.tap(find.byType(Checkbox));
    await tester.pump(const Duration(milliseconds: 400));
    expect(AgreementConsent.accepted, isFalse);
    await tester.tap(find.text('同意'));
    await tester.pump();
    expect(finished, isTrue);
    expect(AgreementConsent.accepted, isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
