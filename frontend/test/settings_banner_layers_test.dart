import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/views/settings/settings_banner_background.dart';

void main() {
  testWidgets('banner switches all six assets and paints spheres', (
    tester,
  ) async {
    final key = GlobalKey();
    for (final brightness in Brightness.values) {
      for (final entry in {
        'red': Colors.red,
        'green': Colors.green,
        'blue': Colors.blue,
      }.entries) {
        final mode = brightness == Brightness.dark ? 'night' : 'light';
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
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('assets/background_${mode}_${entry.key}.svg')),
          findsOneWidget,
        );
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final pixels = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          int pixel(int x, int y) => pixels.getUint32((300 * y + x) * 4);
          expect({
            pixel(10, 135),
            pixel(235, 10),
            pixel(195, 210),
            pixel(150, 110),
          }, hasLength(4));
          image.dispose();
        });
        expect(tester.takeException(), isNull);
      }
    }
  });
}
