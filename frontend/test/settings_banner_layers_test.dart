import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/views/settings/settings_banner_background.dart';

void main() {
  testWidgets('banner paints gradient background and three spheres', (
    tester,
  ) async {
    final key = GlobalKey();
    for (final brightness in Brightness.values) {
      for (final entry in {
        'red': Colors.red,
        'green': Colors.green,
        'blue': Colors.blue,
      }.entries) {
        await tester.pumpWidget(
          Theme(
            data: ThemeData(
              brightness: brightness,
              primaryColor: entry.value,
              colorScheme: ColorScheme.fromSeed(
                seedColor: entry.value,
                brightness: brightness,
              ).copyWith(primary: entry.value),
            ),
            child: Center(
              child: RepaintBoundary(
                key: key,
                child: const SizedBox(
                  width: 300,
                  height: 220,
                  child: SettingsBannerBackground(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(SettingsBannerBackground), findsOneWidget);
        final paint = find.descendant(
          of: find.byType(SettingsBannerBackground),
          matching: find.byType(CustomPaint),
        );
        expect(paint, findsOneWidget);
        expect(tester.widget<CustomPaint>(paint).painter, isNotNull);
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final pixels = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          int pixel(int x, int y) => pixels.getUint32((300 * y + x) * 4);
          // 三颗球心与左上角背景必须是四种不同的颜色。
          expect({
            pixel(10, 10),
            pixel(12, 139),
            pixel(237, 0),
            pixel(195, 210),
          }, hasLength(4));
          image.dispose();
        });
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('横幅缓慢漂移，减少动态效果时回到静态位置', (tester) async {
    final key = GlobalKey();
    Widget banner(bool reduce) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduce),
      child: Center(
        child: RepaintBoundary(
          key: key,
          child: const SizedBox(
            width: 360,
            height: 220,
            child: SettingsBannerBackground(),
          ),
        ),
      ),
    );
    Future<List<int>> pixels() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        image.dispose();
        return bytes!.buffer.asUint8List();
      }))!;
    }

    await tester.pumpWidget(banner(false));
    await tester.pump();
    final initial = await pixels();
    await tester.pump(const Duration(seconds: 3));
    expect(await pixels(), isNot(equals(initial)));
    await tester.pump(const Duration(seconds: 45));
    expect(await pixels(), equals(initial));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(banner(true));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    expect(await pixels(), equals(initial));
  });
}
