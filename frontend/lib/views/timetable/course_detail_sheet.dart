/// 课程详情弹层：展示教学班、周次、教师、助教、校区、节次、调停课、备注与课程资料。
library;

import 'package:flutter/material.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../core/utils/meta_separator.dart';

Future<void> showCourseDetailSheet(
  BuildContext context,
  TimetableCourse course, {
  int? week,
  DateTime? weekStartDate,
}) {
  final isWide = MediaQuery.sizeOf(context).width >= 720;
  if (isWide) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440, maxHeight: 640),
          child: CourseDetailSheet(course: course, week: week, weekStartDate: weekStartDate, onClose: () => Navigator.of(ctx).pop()),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.78),
      child: CourseDetailSheet(course: course, week: week, weekStartDate: weekStartDate, onClose: () => Navigator.of(ctx).pop()),
    ),
  );
}

class CourseDetailSheet extends StatelessWidget {
  final TimetableCourse course;
  final int? week;
  final DateTime? weekStartDate;
  final VoidCallback? onClose;

  const CourseDetailSheet({
    super.key,
    required this.course,
    this.week = 1,
    this.weekStartDate,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final weekDays = const <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final weekdayText = course.weekday >= 1 && course.weekday <= 7 ? weekDays[course.weekday - 1] : '';
    final timeText = joinMeta([weekdayText, course.sections.isEmpty ? null : '第${course.sections.join('、')}节', course.timeRangeText]);
    final weekText = course.weekText.isNotEmpty
        ? course.weekText
        : (course.weeks.isEmpty ? '' : '${(course.weeks.toList()..sort()).join(',')}周');
    final statusText = course.statusText.isNotEmpty
        ? course.statusText
        : (course.isMakeup ? '补课' : (course.isCancelled ? '停课' : ''));

    final rows = <Widget>[];
    void addRow(IconData icon, String label, String value) {
      if (value.trim().isEmpty) return;
      rows.add(_detailRow(
        context,
        icon: icon,
        label: label,
        content: Text(
          value,
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface, height: 1.4),
        ),
      ));
    }

    addRow(Icons.class_rounded, '教学班', joinMeta([course.ktmcName, course.courseType.isEmpty ? null : course.courseType]));
    addRow(Icons.calendar_month_rounded, '周次', weekText);
    addRow(Icons.schedule_rounded, '节次', timeText);
    addRow(Icons.person_rounded, '教师', course.teacher);
    addRow(Icons.support_agent_rounded, '助教', course.assistant);
    addRow(Icons.location_on_outlined, '校区', joinMeta([course.campus, course.classroom]));
    addRow(Icons.event_busy_rounded, '状态', statusText);
    addRow(Icons.credit_card_rounded, '学分', course.credit);
    addRow(Icons.notes_rounded, '备注', course.note);

    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      course.kcName.isEmpty ? '未命名课程' : course.kcName,
                      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (onClose != null)
                    IconButton(
                      tooltip: '关闭',
                      onPressed: onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ...rows,
                    if (course.attachments.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      _detailRow(
                        context,
                        icon: Icons.attach_file_rounded,
                        label: '课程资料',
                        content: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final name in course.attachments)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 3),
                                child: Text(name, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4)),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Widget content,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 20,
            child: Center(child: Icon(icon, size: 17, color: scheme.onSurfaceVariant)),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 64,
            height: 20,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.2,
                ),
              ),
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }
}
