/// 课表固定柔和配色板：按课程号/教学班稳定 hash，深浅色各自适配对比度。
library;

import 'package:flutter/material.dart';

class CoursePaletteEntry {
  final Color lightBackground;
  final Color lightForeground;
  final Color lightAccent;
  final Color darkBackground;
  final Color darkForeground;
  final Color darkAccent;

  const CoursePaletteEntry({
    required this.lightBackground,
    required this.lightForeground,
    required this.lightAccent,
    required this.darkBackground,
    required this.darkForeground,
    required this.darkAccent,
  });
}

const List<CoursePaletteEntry> coursePalette = <CoursePaletteEntry>[
  CoursePaletteEntry(
    lightBackground: Color(0xFFFDE8EA),
    lightForeground: Color(0xFF6E1B26),
    lightAccent: Color(0xFFC4515D),
    darkBackground: Color(0xFF45262B),
    darkForeground: Color(0xFFFFE1E4),
    darkAccent: Color(0xFFF2A0A8),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFFFEEDD),
    lightForeground: Color(0xFF6F3C0E),
    lightAccent: Color(0xFFCB7A32),
    darkBackground: Color(0xFF49301F),
    darkForeground: Color(0xFFFFE6D0),
    darkAccent: Color(0xFFEFB27A),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFFDF3D8),
    lightForeground: Color(0xFF5E4A10),
    lightAccent: Color(0xFFB38A21),
    darkBackground: Color(0xFF443A1E),
    darkForeground: Color(0xFFFAECBE),
    darkAccent: Color(0xFFE3C56A),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFE6F4E6),
    lightForeground: Color(0xFF1D5228),
    lightAccent: Color(0xFF4F9A5D),
    darkBackground: Color(0xFF243C29),
    darkForeground: Color(0xFFD7F3DB),
    darkAccent: Color(0xFF8CC79A),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFDFF3F1),
    lightForeground: Color(0xFF0F4F4A),
    lightAccent: Color(0xFF2C958C),
    darkBackground: Color(0xFF1D3A38),
    darkForeground: Color(0xFFD3F2EF),
    darkAccent: Color(0xFF79C6BE),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFE1EFFB),
    lightForeground: Color(0xFF18456F),
    lightAccent: Color(0xFF3B82C4),
    darkBackground: Color(0xFF21374D),
    darkForeground: Color(0xFFD7EAFB),
    darkAccent: Color(0xFF8ABDEB),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFE6E9FA),
    lightForeground: Color(0xFF24328A),
    lightAccent: Color(0xFF5B6BC6),
    darkBackground: Color(0xFF28304E),
    darkForeground: Color(0xFFDEE2FC),
    darkAccent: Color(0xFF9EA9EF),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFF0E6FB),
    lightForeground: Color(0xFF4D2578),
    lightAccent: Color(0xFF8558BC),
    darkBackground: Color(0xFF362A4D),
    darkForeground: Color(0xFFECE0FA),
    darkAccent: Color(0xFFBEA2E8),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFFBE6F2),
    lightForeground: Color(0xFF722350),
    lightAccent: Color(0xFFBC5A91),
    darkBackground: Color(0xFF45293B),
    darkForeground: Color(0xFFFADFF0),
    darkAccent: Color(0xFFE6A2C8),
  ),
  CoursePaletteEntry(
    lightBackground: Color(0xFFE0F2FB),
    lightForeground: Color(0xFF124C66),
    lightAccent: Color(0xFF3A90B5),
    darkBackground: Color(0xFF1E3846),
    darkForeground: Color(0xFFD5EEFA),
    darkAccent: Color(0xFF8BC5DF),
  ),
];

/// 稳定 hash（FNV-1a），避免 Dart 运行间 hash 随机化导致颜色漂移。
int stableCourseHash(String seed) {
  var hash = 2166136261;
  for (final unit in seed.codeUnits) {
    hash ^= unit;
    hash = (hash * 16777619) & 0xffffffff;
  }
  return hash;
}

CoursePaletteEntry coursePaletteFor(String seed) {
  final index = stableCourseHash(seed).abs() % coursePalette.length;
  return coursePalette[index];
}

Color courseBackground(String seed, Brightness brightness) {
  final e = coursePaletteFor(seed);
  return brightness == Brightness.dark ? e.darkBackground : e.lightBackground;
}

Color courseForeground(String seed, Brightness brightness) {
  final e = coursePaletteFor(seed);
  return brightness == Brightness.dark ? e.darkForeground : e.lightForeground;
}

Color courseAccent(String seed, Brightness brightness) {
  final e = coursePaletteFor(seed);
  return brightness == Brightness.dark ? e.darkAccent : e.lightAccent;
}

/// 叠加日程（自定义/讲座）配色。
Color overlayBackground(ColorScheme scheme, {required bool custom}) =>
    custom ? scheme.secondaryContainer : scheme.tertiaryContainer;
Color overlayForeground(ColorScheme scheme, {required bool custom}) =>
    custom ? scheme.onSecondaryContainer : scheme.onTertiaryContainer;
Color overlayAccent(ColorScheme scheme, {required bool custom}) =>
    custom ? scheme.secondary : scheme.tertiary;
