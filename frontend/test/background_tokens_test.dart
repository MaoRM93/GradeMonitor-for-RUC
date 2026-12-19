import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:material_color_utilities/hct/hct.dart';

void main() {
  for (final mode in Brightness.values) {
    test('预设与动态主题的背景明度和组件映射 $mode', () {
      addTearDown(() => AppTheme.setDynamicPalette(null));
      for (final seed in [
        Colors.black,
        Colors.red,
        Colors.green,
        Colors.blue,
      ]) {
        for (final source in ['monet', 'wallpaper']) {
          AppTheme.setDynamicPalette(
            DynamicColorPalette(source: source, seed: seed),
          );
          for (final preset in ThemePreset.values) {
            final theme = AppTheme.themeFor(preset, mode);
            final b = theme.backgrounds;
            final cs = theme.colorScheme;
            final ordered = [
              b.background,
              b.surface,
              b.surfaceContainer,
              b.surfaceElevated,
              b.navigationSurface,
              b.selectedSurface,
            ];
            final tones = ordered
                .map((c) => Hct.fromInt(c.toARGB32()).tone)
                .toList();
            for (var i = 1; i < tones.length; i++) {
              expect(
                (tones[i] - tones[i - 1]) * (mode == Brightness.dark ? 1 : -1),
                greaterThan(1.4),
                reason: '$preset $seed $tones',
              );
            }
            expect(theme.scaffoldBackgroundColor, b.background);
            expect(theme.cardTheme.color, b.surface);
            expect(AppShape.groupFill(cs), b.surface);
            expect(theme.dialogTheme.backgroundColor, b.surfaceElevated);
            expect(
              theme.navigationBarTheme.backgroundColor,
              b.navigationSurface,
            );
            expect(theme.inputDecorationTheme.fillColor, b.surfaceContainer);
            expect(cs.secondaryContainer, b.selectedSurface);
            expect(cs.error, AppTheme.error);
          }
        }
      }
    });
  }
}
