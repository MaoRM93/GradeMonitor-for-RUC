/// 课程详情弹层：展示教学班、周次、教师、助教、校区、节次、调停课、备注与课程资料。
library;

import 'package:flutter/material.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../core/utils/meta_separator.dart';

Future<T?> _showResponsiveDetailModal<T>(
  BuildContext context,
  Widget Function(BuildContext ctx) builder,
) {
  final isWide = MediaQuery.sizeOf(context).width >= 720;
  if (isWide) {
    return showDialog<T>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440, maxHeight: 640),
          child: builder(ctx),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.78),
      child: builder(ctx),
    ),
  );
}

Future<void> showCourseDetailSheet(
  BuildContext context,
  TimetableCourse course, {
  int? week,
  DateTime? weekStartDate,
  List<TimetableCourse> hiddenCourses = const [],
}) {
  return _showResponsiveDetailModal<void>(
    context,
    (ctx) => CourseDetailSheet(
      course: course,
      week: week,
      weekStartDate: weekStartDate,
      hiddenCourses: hiddenCourses,
      onClose: () => Navigator.of(ctx).pop(),
    ),
  );
}

/// 展示自定义个人日程详情；返回 `true` 表示用户点击了“编辑”。
Future<bool?> showCustomScheduleDetailSheet(
  BuildContext context,
  CustomScheduleItem item, {
  DateTime? targetDate,
}) {
  return _showResponsiveDetailModal<bool>(
    context,
    (ctx) => CustomScheduleDetailSheet(
      item: item,
      targetDate: targetDate,
      onClose: () => Navigator.of(ctx).pop(false),
      onEdit: () => Navigator.of(ctx).pop(true),
    ),
  );
}

class CourseDetailSheet extends StatelessWidget {
  final TimetableCourse course;
  final int? week;
  final DateTime? weekStartDate;
  final List<TimetableCourse> hiddenCourses;
  final VoidCallback? onClose;

  const CourseDetailSheet({
    super.key,
    required this.course,
    this.week = 1,
    this.weekStartDate,
    this.hiddenCourses = const [],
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

    return _ScheduleDetailShell(
      title: course.kcName.isEmpty ? '未命名课程' : course.kcName,
      onClose: onClose,
      rows: [
        ...rows,
        if (hiddenCourses.isNotEmpty) ...[
          const Divider(height: 16),
          Text(
            hiddenCourses.length == 1
                ? '这个格子里还有一门课程'
                : '这个格子里还有 ${hiddenCourses.length} 门课程',
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          for (final hc in hiddenCourses)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                [
                  hc.kcName.isEmpty ? '未命名课程' : hc.kcName,
                  if (hc.ktmcName.isNotEmpty) hc.ktmcName,
                  if (hc.teacher.isNotEmpty) hc.teacher,
                  if (hc.isCancelled) '停课' else if (hc.isMakeup) '补课',
                ].join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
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
    );
  }
}

/// 自定义日程详情弹层：复用课程详情弹层样式，并给出“编辑”入口。
class CustomScheduleDetailSheet extends StatelessWidget {
  final CustomScheduleItem item;
  final DateTime? targetDate;
  final VoidCallback? onClose;
  final VoidCallback? onEdit;

  const CustomScheduleDetailSheet({
    super.key,
    required this.item,
    this.targetDate,
    this.onClose,
    this.onEdit,
  });

  static String _pad2(int value) => value.toString().padLeft(2, '0');

  static bool _isAllDay(DateTime start, DateTime end) =>
      start.hour == 0 &&
      start.minute == 0 &&
      ((end.hour == 23 && end.minute >= 59) ||
          (end.hour == 0 && end.minute == 0 && end.isAfter(start)));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final displayDate = targetDate ?? item.start;
    const weekDays = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final weekdayText = displayDate.weekday >= 1 && displayDate.weekday <= 7
        ? weekDays[displayDate.weekday - 1]
        : '';
    final dateText = joinMeta([
      '${displayDate.year}-${_pad2(displayDate.month)}-${_pad2(displayDate.day)}',
      weekdayText,
    ]);
    final timeText = _isAllDay(item.start, item.end)
        ? '全天'
        : '${_pad2(item.start.hour)}:${_pad2(item.start.minute)} - '
            '${_pad2(item.end.hour)}:${_pad2(item.end.minute)}';
    final sortedWeeks = item.weeks.toSet().toList()..sort();
    final weekText = sortedWeeks.isEmpty ? '' : '${sortedWeeks.join(',')}周';
    final recurrenceText = switch (item.recurrence) {
      'daily' => '每天',
      'weekly' => '每周',
      _ => '',
    };

    final rows = <Widget>[];
    void addRow(IconData icon, String label, String value) {
      if (value.trim().isEmpty) return;
      rows.add(
        _detailRow(
          context,
          icon: icon,
          label: label,
          content: Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface, height: 1.4),
          ),
        ),
      );
    }

    addRow(Icons.calendar_today_rounded, '日期', dateText);
    addRow(Icons.schedule_rounded, '时间', timeText);
    addRow(Icons.calendar_month_rounded, '周次', weekText);
    addRow(Icons.repeat_rounded, '重复', recurrenceText);
    addRow(Icons.location_on_outlined, '地点', item.location);
    addRow(Icons.notes_rounded, '备注', item.note);

    return _ScheduleDetailShell(
      title: item.title.trim().isEmpty ? '未命名日程' : item.title.trim(),
      onClose: onClose,
      rows: rows,
      footer: onEdit == null
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  key: const ValueKey('custom_schedule_detail_edit_button'),
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('编辑'),
                  style: FilledButton.styleFrom(
                    shape: const StadiumBorder(),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  ),
                ),
              ),
            ),
    );
  }
}

class _ScheduleDetailShell extends StatelessWidget {
  const _ScheduleDetailShell({
    required this.title,
    required this.rows,
    this.onClose,
    this.footer,
  });

  final String title;
  final List<Widget> rows;
  final VoidCallback? onClose;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                      title,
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
                  children: rows,
                ),
              ),
            ),
            ?footer,
          ],
        ),
      ),
    );
  }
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
