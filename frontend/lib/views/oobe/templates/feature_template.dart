import 'package:flutter/material.dart';

import '../models/oobe_models.dart';

/// 通用功能模板：标题层级与可选图注。
/// 动态预览由统一页面框架放在本模板前方，任一文本字段为空时不占空间。
class FeatureTemplate extends StatelessWidget {
  const FeatureTemplate({super.key, required this.config});
  final OobeFeature config;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasHeading = config.heading.isNotEmpty;
    final hasSub = config.subheading.isNotEmpty;
    final hasBody = config.body.isNotEmpty;
    final hasCaption = config.caption.isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasHeading)
          Text(
            config.heading,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              height: 1.26,
              letterSpacing: -.3,
              color: scheme.onSurface,
            ),
          ),
        if (hasSub) ...[
          if (hasHeading) const SizedBox(height: 8),
          Text(
            config.subheading,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              height: 1.45,
              color: scheme.onSurface.withValues(alpha: .82),
            ),
          ),
        ],
        if (hasBody) ...[
          if (hasHeading || hasSub) const SizedBox(height: 8),
          Text(
            config.body,
            style: TextStyle(
              fontSize: 14.5,
              height: 1.65,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (hasCaption) ...[
          if (hasBody || hasHeading || hasSub) const SizedBox(height: 10),
          Text(
            config.caption,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: scheme.onSurfaceVariant.withValues(alpha: .75),
            ),
          ),
        ],
      ],
    );
  }
}
