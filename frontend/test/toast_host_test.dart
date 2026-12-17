import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/widgets/toast_host.dart';

void main() {
  testWidgets('自绘提示在顶部，连续调用只保留最新一条', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: toastNavigatorKey,
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );

    ToastHost().show('第一条提示');
    ToastHost().show('第二条提示');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('第一条提示'), findsNothing);
    final latest = find.text('第二条提示');
    expect(latest, findsOneWidget);
    expect(
      tester.getCenter(latest).dy,
      lessThan(tester.getSize(find.byType(Scaffold)).height / 2),
    );

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(latest, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
