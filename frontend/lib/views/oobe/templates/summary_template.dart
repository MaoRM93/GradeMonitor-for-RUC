import 'package:flutter/material.dart';

import '../models/oobe_models.dart';

/// 完成 / 更新汇总模板：条目列表根据功能配置自动生成。
class SummaryTemplate extends StatelessWidget {
  const SummaryTemplate({super.key, required this.config});
  final OobeFeature config;

  static IconData icon(String name) => switch (name) {
    'grade' => Icons.school_rounded,
    'chart' => Icons.show_chart_rounded,
    'lecture' => Icons.groups_rounded,
    'calendar' => Icons.calendar_month_rounded,
    'schedule' => Icons.schedule_rounded,
    'palette' => Icons.palette_rounded,
    'notifications' => Icons.notifications_rounded,
    _ => Icons.check_circle_outline_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = config.summaryItems;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (config.heading.isNotEmpty)
          Text(
            config.heading,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              height: 1.26,
              color: scheme.onSurface,
            ),
          ),
        if (config.subheading.isNotEmpty) ...[
          if (config.heading.isNotEmpty) const SizedBox(height: 8),
          Text(
            config.subheading,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface.withValues(alpha: .82),
            ),
          ),
        ],
        if (config.body.isNotEmpty) ...[
          if (config.heading.isNotEmpty || config.subheading.isNotEmpty)
            const SizedBox(height: 8),
          Text(
            config.body,
            style: TextStyle(
              fontSize: 14.5,
              height: 1.65,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (config.caption.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            config.caption,
            style: TextStyle(
              fontSize: 12,
              color: scheme.onSurfaceVariant.withValues(alpha: .75),
            ),
          ),
        ],
        if (items.isNotEmpty) ...[
          const SizedBox(height: 18),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                      color: scheme.onSurface,
                    ),
                  ),
                  if (item.subtitle.isNotEmpty)
                    Text(
                      item.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
