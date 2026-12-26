import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/widgets/ios_preview_notice.dart';

void main() {
  testWidgets('小屏大字下可阅读风险说明并确认体验', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var confirmed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: IosPreviewNotice(onAcknowledged: () => confirmed = true),
        ),
      ),
    );
    expect(find.text('iOS 版仅供体验'), findsOneWidget);
    expect(find.textContaining('请勿将 iOS 版作为主力版本'), findsOneWidget);
    expect(confirmed, isFalse);
    await tester.tap(find.text('我已了解，继续体验'));
    expect(confirmed, isTrue);
    expect(tester.takeException(), isNull);
  });
}
