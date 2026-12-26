import 'dart:io';
import 'package:material_color_utilities/hct/hct.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../service/android_platform_service.dart';
import '../service/ui_prefs_service.dart';

enum ThemePreset {
  dynamic,
  rucRed,
  glacierBlue,
  sageGreen,
  snowWhite,
  obsidianGold,
  classicBlue,
}

extension ThemePresetInfo on ThemePreset {
  String get id => switch (this) {
    ThemePreset.dynamic => 'dynamic',
    ThemePreset.classicBlue => 'classic_blue',
    ThemePreset.rucRed => 'ruc_red',
    ThemePreset.glacierBlue => 'glacier_blue',
    ThemePreset.sageGreen => 'sage_green',
    ThemePreset.snowWhite => 'snow_white',
    ThemePreset.obsidianGold => 'obsidian_gold',
  };

  String get label => switch (this) {
    ThemePreset.dynamic => '动态取色',
    ThemePreset.rucRed => '经典红',
    ThemePreset.glacierBlue => '冰川蓝',
    ThemePreset.sageGreen => '鼠尾草绿',
    ThemePreset.snowWhite => '典雅灰',
    ThemePreset.obsidianGold => '古檀褐',
    ThemePreset.classicBlue => '经典蓝',
  };

  String get description => switch (this) {
    ThemePreset.dynamic => '跟随系统壁纸与主题色自动适配',
    ThemePreset.rucRed => '庄重温暖的经典红',
    ThemePreset.glacierBlue => '清透冷静的冰川蓝',
    ThemePreset.sageGreen => '安静舒展的鼠尾草绿',
    ThemePreset.snowWhite => '克制、典雅的中性灰',
    ThemePreset.obsidianGold => '温润沉静的古檀褐',
    ThemePreset.classicBlue => '沿用熟悉的清爽蓝色界面',
  };
}

/// 从 Android 原生层读取的动态取色色板（支持 Android 12+ Monet 与 8.1–11 壁纸主色）。
class DynamicColorPalette {
  DynamicColorPalette({
    required this.source,
    required this.seed,
    Map<String, int> colors = const <String, int>{},
  }) : _colors = Map<String, int>.unmodifiable(colors);

  final String source;
  final Color seed;
  final Map<String, int> _colors;

  Color? color(String key) {
    final argb = _colors[key];
    return argb == null ? null : Color(argb);
  }

  Color get previewColor => color('lightPrimary') ?? seed;

  static DynamicColorPalette? fromMap(Map<String, dynamic>? map) {
    if (map == null || map.isEmpty) return null;
    final seedVal = map['seed'];
    if (seedVal is! num) return null;
    final source = (map['source'] ?? 'wallpaper').toString();
    final parsed = <String, int>{};
    for (final entry in map.entries) {
      if (entry.value is num) {
        parsed[entry.key] = (entry.value as num).toInt();
      }
    }
    return DynamicColorPalette(
      source: source,
      seed: Color(seedVal.toInt()),
      colors: parsed,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DynamicColorPalette &&
          source == other.source &&
          seed == other.seed &&
          mapEquals(_colors, other._colors);

  @override
  int get hashCode => Object.hash(
    source,
    seed,
    Object.hashAllUnordered(
      _colors.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

/// Material 表面角色与自绘组件共享同一组不透明色。主题动画逐项插值。
class AppBackgrounds extends ThemeExtension<AppBackgrounds> {
  const AppBackgrounds({
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceContainer,
    required this.navigationSurface,
    required this.selectedSurface,
  });
  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceContainer;
  final Color navigationSurface;
  final Color selectedSurface;
  @override
  AppBackgrounds copyWith({
    Color? background,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceContainer,
    Color? navigationSurface,
    Color? selectedSurface,
  }) => AppBackgrounds(
    background: background ?? this.background,
    surface: surface ?? this.surface,
    surfaceElevated: surfaceElevated ?? this.surfaceElevated,
    surfaceContainer: surfaceContainer ?? this.surfaceContainer,
    navigationSurface: navigationSurface ?? this.navigationSurface,
    selectedSurface: selectedSurface ?? this.selectedSurface,
  );
  @override
  AppBackgrounds lerp(AppBackgrounds? other, double t) => other == null
      ? this
      : AppBackgrounds(
          background: Color.lerp(background, other.background, t)!,
          surface: Color.lerp(surface, other.surface, t)!,
          surfaceElevated: Color.lerp(
            surfaceElevated,
            other.surfaceElevated,
            t,
          )!,
          surfaceContainer: Color.lerp(
            surfaceContainer,
            other.surfaceContainer,
            t,
          )!,
          navigationSurface: Color.lerp(
            navigationSurface,
            other.navigationSurface,
            t,
          )!,
          selectedSurface: Color.lerp(
            selectedSurface,
            other.selectedSurface,
            t,
          )!,
        );
}

extension AppBackgroundTheme on ThemeData {
  AppBackgrounds get backgrounds => extension<AppBackgrounds>()!;
}

// HCT tone 是 CIE L*，与 OKLCH L 的数值刻度不同。低彩度种子保持中性。
AppBackgrounds _backgroundTones(Color seed, bool dark) {
  final source = Hct.fromInt(seed.toARGB32());
  Color tone(double light, double night, double chroma) => Color(
    Hct.from(
      source.hue,
      source.chroma.clamp(0.0, chroma),
      dark ? night : light,
    ).toInt(),
  );
  return AppBackgrounds(
    background: tone(98, 7, 3),
    surface: tone(94, 14, 5),
    surfaceElevated: tone(90, 23, 9),
    surfaceContainer: tone(92, 18, 7),
    navigationSurface: tone(87, 28, 10),
    selectedSurface: tone(79, 39, 21),
  );
}

class _Palette {
  const _Palette(
    this.seed,
    this.primary,
    this.lightOutline,
    this.darkOutline,
    this.darkPrimary,
  );
  final Color seed;
  final Color primary;
  final Color lightOutline;
  final Color darkOutline;
  final Color darkPrimary;
}

/// GradeMonitor 的 Material 3 Expressive 主题工厂。
class AppTheme {
  AppTheme._();

  @visibleForTesting
  static bool? testIsAndroid;

  static bool get isAndroidThemeSupported =>
      testIsAndroid ?? Platform.isAndroid;

  static const ThemePreset fallbackPreset = ThemePreset.rucRed;
  static ThemePreset get defaultPreset =>
      isAndroidThemeSupported ? ThemePreset.dynamic : fallbackPreset;

  static List<ThemePreset> get availablePresets => isAndroidThemeSupported
      ? ThemePreset.values
      : ThemePreset.values
            .where((preset) => preset != ThemePreset.dynamic)
            .toList(growable: false);

  static DynamicColorPalette? _dynamicPalette;
  static bool get hasDynamicPalette => _dynamicPalette != null;

  /// 更新缓存的 Android 动态取色色板；若色板内容未变化返回 false。
  static bool setDynamicPalette(DynamicColorPalette? palette) {
    if (_dynamicPalette == palette) return false;
    _dynamicPalette = palette;
    return true;
  }

  static const Color seedColor = Color(0xFF1E88E5);
  static const Color primaryDeep = Color(0xFF1565C0);
  static const Color primarySky = Color(0xFF0288D1);
  static const Color accentBright = Color(0xFF60A5FA);
  static const Color lightBorder = Color(0xFFE2E8F0);
  static const Color darkBorder = Color(0xFF334155);
  static const Color success = Color(0xFF10B981);
  static const Color warning = Color(0xFFF59E0B);
  static const Color error = Color(0xFFEF4444);

  /// Windows 端显式使用系统自带的微软雅黑；macOS 会按 fallback 回退到苹方。
  /// 这里必须保留为常量，页面中已有 const TextStyle 直接引用此字体名。
  static const String sansFontFamily = 'Microsoft YaHei';
  static const String fontFamily = sansFontFamily;
  static const double fontScale = 1.12;

  static const Map<ThemePreset, _Palette> _palettes = {
    ThemePreset.classicBlue: _Palette(
      seedColor,
      primaryDeep,
      lightBorder,
      darkBorder,
      accentBright,
    ),
    ThemePreset.rucRed: _Palette(
      Color(0xFFAE0B2A),
      Color(0xFFAE0B2A),
      Color(0xFFF0D9DE),
      Color(0xFF52353D),
      Color(0xFFFFB2BE),
    ),
    ThemePreset.glacierBlue: _Palette(
      Color(0xFF34618A),
      Color(0xFF34618A),
      Color(0xFFD7E3EF),
      Color(0xFF3A5265),
      Color(0xFFA9CDEA),
    ),
    ThemePreset.sageGreen: _Palette(
      Color(0xFF486548),
      Color(0xFF486548),
      Color(0xFFD8E3D4),
      Color(0xFF405341),
      Color(0xFFB3CFA9),
    ),
    ThemePreset.snowWhite: _Palette(
      Color(0xFF505B64),
      Color(0xFF505B64),
      Color(0xFFDEE2E4),
      Color(0xFF454D53),
      Color(0xFFD5DFE7),
    ),
    ThemePreset.obsidianGold: _Palette(
      Color(0xFF78602F),
      Color(0xFF78602F),
      Color(0xFFE6DDCA),
      Color(0xFF514938),
      Color(0xFFE2C58C),
    ),
  };

  static ThemePreset presetForId(String? value) {
    if (value == null || value.isEmpty) return defaultPreset;
    final matched = ThemePreset.values.firstWhere(
      (preset) => preset.id == value,
      orElse: () => defaultPreset,
    );
    if (matched == ThemePreset.dynamic && !isAndroidThemeSupported) {
      return defaultPreset;
    }
    return matched;
  }

  static Color previewColor(ThemePreset preset) {
    if (preset == ThemePreset.dynamic) {
      return _dynamicPalette?.previewColor ??
          _palettes[fallbackPreset]!.primary;
    }
    return _palettes[preset]!.primary;
  }

  static ThemeData get lightTheme => lightThemeFor(defaultPreset);
  static ThemeData get darkTheme => darkThemeFor(defaultPreset);
  static ThemeData lightThemeFor(ThemePreset preset) =>
      themeFor(preset, Brightness.light);
  static ThemeData darkThemeFor(ThemePreset preset) =>
      themeFor(preset, Brightness.dark);

  static ThemeData themeFor(ThemePreset preset, Brightness brightness) {
    if (preset == ThemePreset.dynamic) {
      final dyn = _dynamicPalette;
      if (dyn != null) {
        return _themeForDynamic(dyn, brightness);
      }
      return _themeForPalette(_palettes[fallbackPreset]!, brightness);
    }
    return _themeForPalette(_palettes[preset]!, brightness);
  }

  static ThemeData _themeForDynamic(
    DynamicColorPalette dyn,
    Brightness brightness,
  ) {
    final dark = brightness == Brightness.dark;
    final baseScheme = ColorScheme.fromSeed(
      seedColor: dyn.seed,
      dynamicSchemeVariant: Hct.fromInt(dyn.seed.toARGB32()).chroma < 2
          ? DynamicSchemeVariant.monochrome
          : DynamicSchemeVariant.tonalSpot,
      secondary: dyn.color('secondarySeed'),
      tertiary: dyn.color('tertiarySeed'),
      brightness: brightness,
    );

    if (dyn.source == 'monet') {
      final primary = dark
          ? (dyn.color('darkPrimary') ?? baseScheme.primary)
          : (dyn.color('lightPrimary') ?? baseScheme.primary);
      final outline = dark
          ? (dyn.color('darkNeutralVariant700') ?? baseScheme.outlineVariant)
          : (dyn.color('lightNeutralVariant200') ?? baseScheme.outlineVariant);
      final scheme = baseScheme.copyWith(
        primary: primary,
        onPrimary: dark
            ? (dyn.color('darkOnPrimary') ?? baseScheme.onPrimary)
            : (dyn.color('lightOnPrimary') ?? baseScheme.onPrimary),
        primaryContainer: dark
            ? (dyn.color('darkPrimaryContainer') ?? baseScheme.primaryContainer)
            : (dyn.color('lightPrimaryContainer') ??
                  baseScheme.primaryContainer),
        onPrimaryContainer: dark
            ? (dyn.color('darkOnPrimaryContainer') ??
                  baseScheme.onPrimaryContainer)
            : (dyn.color('lightOnPrimaryContainer') ??
                  baseScheme.onPrimaryContainer),
        secondary: dark
            ? (dyn.color('darkSecondary') ?? baseScheme.secondary)
            : (dyn.color('lightSecondary') ?? baseScheme.secondary),
        onSecondary: dark
            ? (dyn.color('darkOnSecondary') ?? baseScheme.onSecondary)
            : (dyn.color('lightOnSecondary') ?? baseScheme.onSecondary),
        secondaryContainer: dark
            ? (dyn.color('darkSecondaryContainer') ??
                  baseScheme.secondaryContainer)
            : (dyn.color('lightSecondaryContainer') ??
                  baseScheme.secondaryContainer),
        onSecondaryContainer: dark
            ? (dyn.color('darkOnSecondaryContainer') ??
                  baseScheme.onSecondaryContainer)
            : (dyn.color('lightOnSecondaryContainer') ??
                  baseScheme.onSecondaryContainer),
        tertiary: dark
            ? (dyn.color('darkTertiary') ?? baseScheme.tertiary)
            : (dyn.color('lightTertiary') ?? baseScheme.tertiary),
        onTertiary: dark
            ? (dyn.color('darkOnTertiary') ?? baseScheme.onTertiary)
            : (dyn.color('lightOnTertiary') ?? baseScheme.onTertiary),
        tertiaryContainer: dark
            ? (dyn.color('darkTertiaryContainer') ??
                  baseScheme.tertiaryContainer)
            : (dyn.color('lightTertiaryContainer') ??
                  baseScheme.tertiaryContainer),
        onTertiaryContainer: dark
            ? (dyn.color('darkOnTertiaryContainer') ??
                  baseScheme.onTertiaryContainer)
            : (dyn.color('lightOnTertiaryContainer') ??
                  baseScheme.onTertiaryContainer),
        outline: outline,
        outlineVariant: outline,
        onSurface: dark
            ? (dyn.color('lightNeutral100') ?? baseScheme.onSurface)
            : (dyn.color('lightNeutral900') ?? baseScheme.onSurface),
        onSurfaceVariant: dark
            ? (dyn.color('darkNeutralVariant200') ??
                  baseScheme.onSurfaceVariant)
            : (dyn.color('lightNeutralVariant700') ??
                  baseScheme.onSurfaceVariant),
        inverseSurface: dark
            ? (dyn.color('lightNeutral100') ?? baseScheme.inverseSurface)
            : (dyn.color('lightNeutral800') ?? baseScheme.inverseSurface),
        onInverseSurface: dark
            ? (dyn.color('darkNeutral800') ?? baseScheme.onInverseSurface)
            : (dyn.color('lightNeutral50') ?? baseScheme.onInverseSurface),
        inversePrimary: dark
            ? (dyn.color('lightPrimary') ?? baseScheme.inversePrimary)
            : (dyn.color('darkPrimary') ?? baseScheme.inversePrimary),
        error: error,
      );
      return _buildThemeData(
        scheme: scheme,
        seed: dyn.seed,
        outline: outline,
        brightness: brightness,
      );
    }

    final primary = baseScheme.primary;
    final outline = dark
        ? baseScheme.outlineVariant
        : Color.alphaBlend(
            primary.withValues(alpha: .16),
            baseScheme.outlineVariant,
          );
    final scheme = baseScheme.copyWith(
      outline: outline,
      outlineVariant: outline,
      error: error,
    );
    return _buildThemeData(
      scheme: scheme,
      seed: dyn.seed,
      outline: outline,
      brightness: brightness,
    );
  }

  static ThemeData _themeForPalette(_Palette p, Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final outline = dark ? p.darkOutline : p.lightOutline;
    final primary = dark ? p.darkPrimary : p.primary;
    final scheme = ColorScheme.fromSeed(
      seedColor: p.seed,
      brightness: brightness,
      primary: primary,
      onPrimary: dark ? Colors.black : Colors.white,
      outline: outline,
      error: error,
    );
    return _buildThemeData(
      scheme: scheme,
      seed: p.seed,
      outline: outline,
      brightness: brightness,
    );
  }

  static ThemeData _buildThemeData({
    required ColorScheme scheme,
    required Color seed,
    required Color outline,
    required Brightness brightness,
  }) {
    final dark = brightness == Brightness.dark;
    final tones = _backgroundTones(seed, dark);
    final bg = tones.background;
    final surface = tones.surface;
    // Material 内置组件和自绘组件共享同一组角色，避免各页面额外混色。
    scheme = scheme.copyWith(
      surface: surface,
      surfaceContainerLowest: bg,
      surfaceContainerLow: surface,
      surfaceContainer: tones.surfaceContainer,
      surfaceContainerHigh: tones.surfaceElevated,
      surfaceContainerHighest: tones.surfaceElevated,
      secondaryContainer: tones.selectedSurface,
    );
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final activeFontFamily = isWindows ? 'Segoe UI' : sansFontFamily;
    final activeFontFallback = isWindows
        ? const ['Microsoft YaHei UI', 'Microsoft YaHei', 'Noto Sans CJK SC']
        : const [
            'PingFang SC',
            'Microsoft YaHei UI',
            'Microsoft YaHei',
            'Noto Sans CJK SC',
          ];
    final type = Typography.material2021();
    final basicText = (dark ? type.white : type.black)
        .merge(type.englishLike)
        .apply(
          fontFamily: activeFontFamily,
          fontFamilyFallback: activeFontFallback,
        );
    final text = basicText.copyWith(
      displayLarge: basicText.displayLarge?.copyWith(
        fontWeight: FontWeight.w400,
      ),
      displayMedium: basicText.displayMedium?.copyWith(
        fontWeight: FontWeight.w400,
      ),
      displaySmall: basicText.displaySmall?.copyWith(
        fontWeight: FontWeight.w400,
      ),
      headlineLarge: basicText.headlineLarge?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      headlineMedium: basicText.headlineMedium?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      headlineSmall: basicText.headlineSmall?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      titleLarge: basicText.titleLarge?.copyWith(fontWeight: FontWeight.w500),
      titleMedium: basicText.titleMedium?.copyWith(fontWeight: FontWeight.w500),
    );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: brightness,
      scaffoldBackgroundColor: bg,
      extensions: [tones],
      cardColor: surface,
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: tones.navigationSurface,
        indicatorColor: tones.selectedSurface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      searchBarTheme: SearchBarThemeData(
        backgroundColor: WidgetStatePropertyAll(tones.surfaceContainer),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(tones.surfaceElevated),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      fontFamily: activeFontFamily,
      fontFamilyFallback: activeFontFallback,
      textTheme: text,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.windows: _SlideFromRightPageTransitionsBuilder(),
          TargetPlatform.linux: _SlideFromRightPageTransitionsBuilder(),
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
          fontFamily: activeFontFamily,
          fontFamilyFallback: activeFontFallback,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        margin: EdgeInsets.zero,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: AppShape.outer),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: tones.navigationSurface,
        elevation: 0,
        indicatorColor: tones.selectedSurface,
        indicatorShape: RoundedRectangleBorder(borderRadius: AppShape.inner),
        selectedIconTheme: IconThemeData(
          color: scheme.onPrimaryContainer,
          size: 22,
        ),
        unselectedIconTheme: IconThemeData(
          color: scheme.onSurfaceVariant,
          size: 22,
        ),
        selectedLabelTextStyle: TextStyle(
          color: scheme.onPrimaryContainer,
          fontWeight: FontWeight.w500,
        ),
        unselectedLabelTextStyle: TextStyle(color: scheme.onSurfaceVariant),
        labelType: NavigationRailLabelType.all,
        groupAlignment: -.35,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tones.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        insetPadding: isAndroidThemeSupported
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 20)
            : null,
        shape: RoundedRectangleBorder(borderRadius: AppShape.outer),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: tones.surfaceContainer,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        floatingLabelStyle: TextStyle(color: scheme.primary),
        border: OutlineInputBorder(
          borderRadius: AppShape.inner,
          borderSide: BorderSide(color: outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: AppShape.inner,
          borderSide: BorderSide(color: outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppShape.inner,
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: AppShape.inner,
          borderSide: const BorderSide(color: error),
        ),
      ),
      dividerTheme: DividerThemeData(color: outline, thickness: .7, space: 1),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: scheme.primary,
        inactiveTrackColor: scheme.primary.withValues(alpha: .16),
        thumbColor: scheme.primary,
        overlayColor: scheme.primary.withValues(alpha: .12),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.outline,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? scheme.primary.withValues(alpha: .35)
              : scheme.surfaceContainerHighest,
        ),
      ),
      // 按钮不是"容器"，不参与外轮廓的大小圆角层级：按 M3 默认形态走胶囊，
      // 该大就大。把它压成 8px 的圆角矩形会让所有操作按钮退化成表格单元格。
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(shape: const StadiumBorder()),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: const StadiumBorder()),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          shape: const StadiumBorder(),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: tones.surfaceContainer,
        selectedColor: tones.selectedSurface,
        shape: const StadiumBorder(),
        side: BorderSide.none,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        modalBackgroundColor: AppShape.overlayFill(scheme),
        modalElevation: 12,
        shadowColor: Colors.black54,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        // 浅底与阴影使弹出菜单从页面表面浮起。
        color: AppShape.overlayFill(scheme),
        elevation: 8,
        shadowColor: Colors.black54,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: AppShape.outer),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: AppShape.inner,
        ),
        textStyle: TextStyle(
          fontSize: 12,
          color: scheme.onInverseSurface,
          fontFamily: activeFontFamily,
          fontFamilyFallback: activeFontFallback,
        ),
      ),
    );
    return base.copyWith(
      textTheme: base.textTheme.apply(
        displayColor: scheme.onSurface,
        bodyColor: scheme.onSurface,
      ),
    );
  }
}

/// 全程序统一的形状语言。
///
/// 一条规则贯穿所有界面：**只有容器最外侧的四角使用大圆角，其余全部小圆角**。
/// 层级关系一律靠表面色差表达，不使用阴影 —— 阴影会在深色模式与
/// 多种主题色下产生脏边，而色差在任何主题下都成立。
class AppShape {
  AppShape._();

  /// 主页仪表板组合卡片专用的大圆角。
  ///
  /// 只有仪表板底部那组统计卡用这个值，其余所有容器一律用 [cornerLarge]。
  static const double cornerHero = 32;

  /// 除仪表板外，所有容器最外侧四角的大圆角。
  static const double cornerLarge = 20;

  /// 容器内部所有元素的小圆角。
  static const double cornerSmall = 8;

  /// 同组元素之间露出的底色缝隙。
  static const double gapInner = 2;

  /// 相邻内容组之间的间距。
  static const double gapGroup = 14;

  /// 相邻版块之间的间距。
  static const double gapSection = 24;

  static const Radius heroRadius = Radius.circular(cornerHero);
  static const Radius largeRadius = Radius.circular(cornerLarge);
  static const Radius smallRadius = Radius.circular(cornerSmall);

  /// 仪表板组合卡片：四角全用 [cornerHero]。
  static const BorderRadius hero = BorderRadius.all(heroRadius);

  /// 独立容器：四角全大。
  static const BorderRadius outer = BorderRadius.all(largeRadius);

  /// 容器内部元素：四角全小。
  static const BorderRadius inner = BorderRadius.all(smallRadius);

  /// 竖向分段列表中的一项：整组首尾用大圆角，中间项全小。
  static BorderRadius segmented({required bool first, required bool last}) {
    return BorderRadius.only(
      topLeft: first ? largeRadius : smallRadius,
      topRight: first ? largeRadius : smallRadius,
      bottomLeft: last ? largeRadius : smallRadius,
      bottomRight: last ? largeRadius : smallRadius,
    );
  }

  /// 单行多列组合中的一格：只有整组最左一格的左侧两角、最右一格的右侧
  /// 两角用大圆角，其余（含中间的上下角）一律小圆角。
  ///
  /// 与 [gridCell] 的区别：那个按行列二维推导，这个只按一维左右推导。
  static BorderRadius gridRow({required bool first, required bool last}) {
    return BorderRadius.only(
      topLeft: first ? largeRadius : smallRadius,
      bottomLeft: first ? largeRadius : smallRadius,
      topRight: last ? largeRadius : smallRadius,
      bottomRight: last ? largeRadius : smallRadius,
    );
  }

  /// 网格中的一格：只有整组最外侧的四角用大圆角。
  ///
  /// 目前只有主页仪表板的统计卡用它，因此取 [cornerHero]；
  /// 其余容器走 [outer] / [segmented]，统一 [cornerLarge]。
  static BorderRadius gridCell({
    required bool topRow,
    required bool bottomRow,
    required bool first,
    required bool last,
  }) {
    return BorderRadius.only(
      topLeft: topRow && first ? heroRadius : smallRadius,
      topRight: topRow && last ? heroRadius : smallRadius,
      bottomLeft: bottomRow && first ? heroRadius : smallRadius,
      bottomRight: bottomRow && last ? heroRadius : smallRadius,
    );
  }

  static Color groupFill(ColorScheme scheme) => scheme.surface;
  static Color insetFill(ColorScheme scheme) => scheme.surfaceContainer;
  static Color overlayFill(ColorScheme scheme) => scheme.surfaceContainerHigh;
}

/// 桌面端轻量级右往左滑入页面过渡。
///
/// 替代 Windows/Linux 默认的 [ZoomPageTransitionsBuilder]（中间缩放浮入、
/// 桌面大窗离屏合成开销高易卡顿），使用纯位移动画保持流畅。
class _SlideFromRightPageTransitionsBuilder extends PageTransitionsBuilder {
  const _SlideFromRightPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final primaryCurve = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final secondaryCurve = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    return SlideTransition(
      position: Tween<Offset>(
        begin: Offset.zero,
        end: const Offset(-0.22, 0.0),
      ).animate(secondaryCurve),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(1.0, 0.0),
          end: Offset.zero,
        ).animate(primaryCurve),
        child: RepaintBoundary(child: child),
      ),
    );
  }
}

/// 监听该控制器即可让 MaterialApp 在运行时应用并保存主题选择。
class ThemeController extends ChangeNotifier {
  ThemeController._();
  static final ThemeController instance = ThemeController._();
  ThemePreset _preset = AppTheme.defaultPreset;
  ThemeMode _mode = ThemeMode.system;
  bool _loaded = false;
  ThemePreset get preset => _preset;
  ThemeMode get mode => _mode;
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_loaded) return;
    await UiPrefsService.ensureLoaded();
    if (AppTheme.isAndroidThemeSupported) {
      final raw =
          AndroidPlatformService.instance.cachedDynamicColorData ??
          await AndroidPlatformService.instance.fetchDynamicColorPalette();
      AppTheme.setDynamicPalette(DynamicColorPalette.fromMap(raw));
    }
    _preset = AppTheme.presetForId(
      UiPrefsService.readPref(UiPrefsService.prefThemePreset),
    );
    _mode = switch (UiPrefsService.readPref(UiPrefsService.prefThemeMode)) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    _loaded = true;
    notifyListeners();
  }

  /// 重新拉取 Android 系统动态取色色板（用于壁纸或系统主题变化后实时同步）。
  Future<void> refreshDynamicPalette() async {
    if (!AppTheme.isAndroidThemeSupported) return;
    final raw = await AndroidPlatformService.instance
        .fetchDynamicColorPalette();
    final changed = AppTheme.setDynamicPalette(
      DynamicColorPalette.fromMap(raw),
    );
    if (changed) {
      notifyListeners();
    }
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _preset = AppTheme.defaultPreset;
    _mode = ThemeMode.system;
  }

  Future<void> setPreset(ThemePreset value) async {
    if (_preset == value) return;
    _preset = value;
    notifyListeners();
    await UiPrefsService.writePref(UiPrefsService.prefThemePreset, value.id);
  }

  Future<void> setMode(ThemeMode value) async {
    if (_mode == value) return;
    _mode = value;
    notifyListeners();
    final id = switch (value) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await UiPrefsService.writePref(UiPrefsService.prefThemeMode, id);
  }
}
