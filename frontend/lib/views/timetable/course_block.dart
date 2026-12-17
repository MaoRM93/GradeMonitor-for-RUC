/// 课程块：圆角、固定柔和配色、状态标记与自适应内容密度。
library;

import 'package:flutter/material.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../core/utils/meta_separator.dart';
import 'timetable_palette.dart';

class CourseBlock extends StatelessWidget {
  final TimetableCourse course;

  /// 是否属于当前查看的周（非本周淡化）。
  final bool inCurrentWeek;
  final VoidCallback? onTap;
  final double radius;

  const CourseBlock({
    super.key,
    required this.course,
    this.inCurrentWeek = true,
    this.onTap,
    this.radius = 12,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final seed = course.colorSeed;
    final entry = coursePaletteFor(seed);
    final bg = brightness == Brightness.dark ? entry.darkBackground : entry.lightBackground;
    final fg = brightness == Brightness.dark ? entry.darkForeground : entry.lightForeground;
    final accent = brightness == Brightness.dark ? entry.darkAccent : entry.lightAccent;
    final cancelled = course.isCancelled;
    final makeup = course.isMakeup;

    Widget content = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final showLocation = course.classroom.isNotEmpty || course.campus.isNotEmpty;
        final showTeacher = course.teacher.isNotEmpty && width >= 118 && height >= 74;
        final showSections = width >= 86 && height >= 118 && course.sections.isNotEmpty;
        final titleSize = width < 94 ? 12.0 : 13.0;
        final locationText = joinMeta([course.campus, course.classroom]);
        final decoration = cancelled ? TextDecoration.lineThrough : TextDecoration.none;

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: width < 90 ? 5 : 7, vertical: height < 40 ? 3 : 5),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      course.kcName.isEmpty ? '未命名课程' : course.kcName,
                      maxLines: height < 58 ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: titleSize,
                        fontWeight: FontWeight.w700,
                        color: fg,
                        height: 1.18,
                        decoration: decoration,
                      ),
                    ),
                  ),
                  if (makeup)
                    Container(
                      margin: const EdgeInsets.only(left: 3),
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        '补',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: brightness == Brightness.dark ? entry.darkBackground : Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 10,
                          height: 1.1,
                        ),
                      ),
                    ),
                  if (cancelled)
                    Container(
                      margin: const EdgeInsets.only(left: 3),
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        '停课',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: brightness == Brightness.dark ? entry.darkBackground : Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 10,
                          height: 1.1,
                        ),
                      ),
                    ),
                ],
              ),
              if (height >= 46 && showLocation) ...[
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(Icons.location_on_outlined, size: 12, color: fg.withValues(alpha: 0.85)),
                    const SizedBox(width: 2),
                    Expanded(
                      child: Text(
                        locationText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 11,
                          color: fg.withValues(alpha: 0.9),
                          decoration: decoration,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (height >= 64 && showTeacher) ...[
                const SizedBox(height: 1),
                Row(
                  children: [
                    Icon(Icons.person_outline_rounded, size: 12, color: fg.withValues(alpha: 0.78)),
                    const SizedBox(width: 3),
                    Expanded(
                      child: Text(
                          course.teacher,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10.5,
                            color: fg.withValues(alpha: 0.78),
                            decoration: decoration,
                            height: 1.2,
                          ),
                        ),
                    ),
                  ],
                ),
              ],
              if (showSections && !showTeacher) ...[
                const SizedBox(height: 1),
                Text(
                  course.timeRangeText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 10.5,
                    color: fg.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );

    if (!inCurrentWeek) {
      content = Opacity(opacity: 0.5, child: content);
    }

    final isDark = brightness == Brightness.dark;
    return Semantics(
      button: onTap != null,
      label: joinMeta([
        course.kcName,
        course.statusText.isEmpty ? null : course.statusText,
        course.classroom,
        course.timeRangeText,
      ]),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          splashFactory: InkSparkle.splashFactory,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: accent.withValues(alpha: isDark ? 0.34 : 0.26), width: 0.6),
              gradient: cancelled
                  ? null
                  : LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        accent.withValues(alpha: isDark ? 0.16 : 0.08),
                        Colors.transparent,
                      ],
                    ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                content,
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: 3,
                  child: IgnorePointer(child: ColoredBox(color: accent.withValues(alpha: isDark ? 0.9 : 0.8))),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
