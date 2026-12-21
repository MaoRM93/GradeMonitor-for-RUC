import 'package:flutter/material.dart';

import '../models/oobe_models.dart';

/// 欢迎模板：展示应用名称、真实版本号与标题正文。
/// 预览区由统一页面框架在外部布局，本模板不重复绘制。
class WelcomeTemplate extends StatelessWidget {
  const WelcomeTemplate({
    super.key,
    required this.config,
    required this.appName,
    required this.version,
  });

  final OobeFeature config;
  final String appName;
  final String version;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (config.heading.isNotEmpty)
          Text(
            config.heading,
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w500,
              height: 1.24,
              letterSpacing: -.3,
              color: scheme.onSurface,
            ),
          ),
        if (config.subheading.isNotEmpty) ...[
          if (config.heading.isNotEmpty) const SizedBox(height: 10),
          Text(
            config.subheading,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w500,
              height: 1.4,
              color: scheme.primary,
            ),
          ),
        ],
        if (config.body.isNotEmpty) ...[
          if (config.heading.isNotEmpty || config.subheading.isNotEmpty)
            const SizedBox(height: 10),
          Text(
            config.body,
            style: TextStyle(
              fontSize: 15,
              height: 1.65,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (config.caption.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            config.caption,
            style: TextStyle(
              fontSize: 12,
              color: scheme.onSurfaceVariant.withValues(alpha: .75),
            ),
          ),
        ],
      ],
    );
  }
}
