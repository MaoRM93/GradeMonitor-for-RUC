import 'dart:typed_data';

import 'package:flutter/material.dart';
import '../../backend/service/activities/activity_time.dart';

import 'activity_common_widgets.dart';

/// 活动/讲座详情共用的海报与正文排版。标题、元信息和操作由数据源提供。
class ActivityDetailLayout extends StatelessWidget {
  const ActivityDetailLayout({
    super.key,
    required this.posterUrl,
    required this.metadata,
    this.abstractText = '',
    this.descriptionText = '',
    required this.lookupPoster,
    this.fetchPoster,
    this.showPosterPlaceholder = false,
  });

  final String posterUrl;
  final Widget metadata;
  final String abstractText;
  final String descriptionText;
  final Uint8List? Function(String url) lookupPoster;
  final Future<Uint8List?> Function(String url)? fetchPoster;

  /// 无海报时是否仍保留海报位置；列表来源仍可用。
  final bool showPosterPlaceholder;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final abstract = abstractText.trim();
    final description = descriptionText.trim();
    final showDescription = description.isNotEmpty && description != abstract;
    final hasPoster = posterUrl.trim().isNotEmpty;
    final poster = !hasPoster && !showPosterPlaceholder
        ? null
        : AspectRatio(
            aspectRatio: 5 / 7,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: hasPoster
                  ? () => showActivityPosterLightbox(
                      context,
                      posterUrl,
                      lookup: lookupPoster,
                      fetch: fetchPoster,
                    )
                  : null,
              child: ActivityPoster(
                posterUrl: posterUrl,
                borderRadius: 12,
                fit: BoxFit.contain,
              ),
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            if (poster == null) return metadata;
            if (constraints.maxWidth >= 600) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: metadata),
                  const SizedBox(width: 32),
                  SizedBox(
                    width: (constraints.maxWidth * .28).clamp(176.0, 250.0),
                    child: poster,
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                metadata,
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.center,
                  child: SizedBox(width: 150, child: poster),
                ),
              ],
            );
          },
        ),
        if (abstract.isNotEmpty || showDescription) const SizedBox(height: 18),
        if (abstract.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '简介',
            style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 4),
          Text(abstract, style: textTheme.bodyMedium?.copyWith(height: 1.6)),
        ],
        if (showDescription) ...[
          const SizedBox(height: 12),
          Text(
            '正文',
            style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 4),
          Text(description, style: textTheme.bodyMedium?.copyWith(height: 1.6)),
        ],
      ],
    );
  }
}

/// 北京时间区间。缺失的一端不伪造结束/开始时间；两端都缺失返回空串。
String activityDateRangeText(DateTime? start, DateTime? end) {
  final s = start == null ? '' : formatBeijingDateTime(start);
  final e = end == null ? '' : formatBeijingDateTime(end);
  if (s.isEmpty && e.isEmpty) return '';
  if (s.isEmpty) return '至 $e';
  if (e.isEmpty) return '$s 起';
  return '$s 至 $e';
}

/// 详情元信息图标行；空文本直接隐藏。
class ActivityDetailInfoRow extends StatelessWidget {
  const ActivityDetailInfoRow({
    super.key,
    required this.icon,
    required this.text,
  });
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}
