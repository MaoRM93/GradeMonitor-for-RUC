import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/views/timetable/course_detail_sheet.dart';
import 'package:grademonitor/views/timetable/custom_schedule_dialog.dart';

void main() {
  testWidgets('自定义日程详情弹层复用课程详情结构并可通过编辑按钮进入编辑框', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final item = CustomScheduleItem(
      id: 'custom_1',
      title: '组会汇报',
      start: DateTime(2026, 9, 9, 15, 0),
      end: DateTime(2026, 9, 9, 16, 30),
      location: '明德楼402',
      note: '准备 PPT',
      recurrence: 'weekly',
      weeks: const [1, 3],
    );

    bool? openedEdit;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async {
                final shouldEdit = await showCustomScheduleDetailSheet(
                  context,
                  item,
                  targetDate: DateTime(2026, 9, 9),
                );
                openedEdit = shouldEdit == true;
                if (shouldEdit == true && context.mounted) {
                  await showCustomScheduleDialog(context, existing: item);
                }
              },
              child: const Text('打开深链'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开深链'));
    await tester.pumpAndSettle();

    expect(find.byType(CustomScheduleDetailSheet), findsOneWidget);
    expect(find.byType(CustomScheduleDialog), findsNothing);
    expect(find.text('组会汇报'), findsOneWidget);
    expect(find.text('日期'), findsOneWidget);
    expect(find.textContaining('2026-09-09'), findsOneWidget);
    expect(find.textContaining('周三'), findsOneWidget);
    expect(find.text('时间'), findsOneWidget);
    expect(find.text('15:00 - 16:30'), findsOneWidget);
    expect(find.text('周次'), findsOneWidget);
    expect(find.text('1,3周'), findsOneWidget);
    expect(find.text('重复'), findsOneWidget);
    expect(find.text('每周'), findsOneWidget);
    expect(find.text('地点'), findsOneWidget);
    expect(find.text('明德楼402'), findsOneWidget);
    expect(find.text('备注'), findsOneWidget);
    expect(find.text('准备 PPT'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('custom_schedule_detail_edit_button')));
    await tester.pumpAndSettle();

    expect(openedEdit, isTrue);
    expect(find.byType(CustomScheduleDetailSheet), findsNothing);
    expect(find.byType(CustomScheduleDialog), findsOneWidget);
    expect(find.text('编辑日程'), findsOneWidget);
  });
}
