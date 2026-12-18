import 'package:flutter/material.dart';

import 'activity_common_widgets.dart';

/// 讲座卡片的纯展示布局。桌面与窄屏共用移动卡片尺寸，数据源只提供内容与操作。
/// 原学务卡片、职业讲座卡片都通过此布局排版，避免两套卡片逐渐分叉。
class ActivityCardLayout extends StatelessWidget {
  const ActivityCardLayout({
    super.key,
    required this.posterUrl,
    required this.title,
    required this.footer,
    this.timeRange = '',
    this.location = '',
    this.auxiliary = '',
    this.selected = false,
    this.onTap,
  });

  final String posterUrl;
  final String title;
  final String timeRange;
  final String location;

  /// 例如学务的类别与参与分、职业平台的学时。缺省不占行。
  final String auxiliary;
  final bool selected;
  final VoidCallback? onTap;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    TextStyle? detailStyle = textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 96,
                child: AspectRatio(
                  aspectRatio: 5 / 7,
                  child: ActivityPoster(posterUrl: posterUrl, borderRadius: 10),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 96 * 7 / 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w500,
                              height: 1.3,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (auxiliary.isNotEmpty)
                            Text(
                              auxiliary,
                              style: detailStyle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (timeRange.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(top: 1.5),
                                  child: Icon(
                                    Icons.schedule_rounded,
                                    size: 13,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    timeRange,
                                    style: detailStyle,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (location.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                Icon(
                                  Icons.place_outlined,
                                  size: 13,
                                  color: scheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    location,
                                    style: detailStyle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                      Column(
                        children: [
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            height: 36,
                            child: footer,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
