import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/curriculum_service.dart';
import 'package:grademonitor/views/progress/major_picker.dart';
import 'package:grademonitor/widgets/curriculum_choice_dialog.dart';

void main() {
  testWidgets('两种方案分别返回，好只关闭', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    for (final entry in {
      '大类培养方案': CurriculumChoice.general,
      '拔尖创新人才培养方案（双学位）': CurriculumChoice.top,
      '好': null,
    }.entries) {
      final result = showCurriculumChoice(
        tester.element(find.byType(Scaffold)),
      );
      await tester.pumpAndSettle();
      expect(find.text('请选择您要查看的方案'), findsOneWidget);
      expect(find.byType(Text), findsNWidgets(4));
      for (final label in ['大类培养方案', '拔尖创新人才培养方案（双学位）']) {
        final tile = tester.widget<Material>(
          find.ancestor(of: find.text(label), matching: find.byType(Material)).first,
        );
        expect(tile.color, Colors.white);
        expect(tile.borderRadius, isNotNull);
        expect(tile.clipBehavior, Clip.antiAlias);
      }
      await tester.tap(find.text(entry.key));
      await tester.pumpAndSettle();
      expect(await result, entry.value);
    }
  });

  test('两类 PDF 分开解密，年级不重复', () async {
    const dir = '../assets/curricula';
    expect(CurriculumService.availableGrades(curriculaDir: dir), [
      '2024',
      '2025',
      '2026',
    ]);
    for (final year in ['2024', '2025', '2026']) {
      expect(
        CurriculumService.remoteDownloadUrls('$year-top').first,
        endsWith('/curricula-v1/$year-top.pdf.enc'),
      );
      final bytes = await CurriculumService.decrypt(
        '$year-top',
        curriculaDir: dir,
      );
      expect(ascii.decode(bytes.take(5).toList()), '%PDF-');
    }
  });

  testWidgets('每个年级都能在专业列表选中拔尖或双学位', (tester) async {
    final years =
        jsonDecode(
              File('assets/curricula/curriculum_plan.json').readAsStringSync(),
            )['years']
            as Map;
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    for (final year in years.keys) {
      final data = years[year];
      final majors = [for (final m in data['majors']) m['name'] as String];
      expect(majors.length, {'2024': 126, '2025': 114, '2026': 121}[year]);
      final name = majors.firstWhere(
        (n) => n.contains('双学') || n.contains('国民经济—数据科学'),
      );
      final result = showMajorPicker(
        tester.element(find.byType(Scaffold)),
        majors: majors,
      );
      await tester.pumpAndSettle();
      for (final major in majors) {
        expect(find.text(major), findsOneWidget);
      }
      await tester.ensureVisible(find.text(name));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(await result, name);
    }
  });
}
