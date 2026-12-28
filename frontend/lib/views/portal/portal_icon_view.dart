/// 门户入口图标统一渲染组件：
/// - 规整/直角满版图标（`iconFillMode == 'cover'`）：无底板，等比放大并圆角裁切填满；
/// - 圆形或不规则透明图标（`iconFillMode == 'plate'`）：保留统一浅底板与留白以保持视觉一致；
/// - 圆角收敛为 `size * 0.25`（例如 44px 时为 11px），避免过度鹅卵石化。
library;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'package:grademonitor/backend/service/portal/portal_models.dart';

class PortalIconView extends StatelessWidget {
  const PortalIconView({
    super.key,
    required this.entry,
    this.size = 44,
  });

  final PortalEntry entry;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(size * 0.25);
    final asset = entry.iconAsset;
    final isSvg = asset.toLowerCase().endsWith('.svg');

    if (asset.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: radius,
        ),
        child: Icon(
          Icons.apps_rounded,
          size: size * 0.52,
          color: colorScheme.onSurfaceVariant,
        ),
      );
    }

    if (entry.useCoverIcon) {
      return ClipRRect(
        borderRadius: radius,
        child: SizedBox(
          width: size,
          height: size,
          child: isSvg
              ? SvgPicture.asset(
                  asset,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  placeholderBuilder: (_) => Container(
                    color: Colors.white,
                  ),
                )
              : Image.asset(
                  asset,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(
                    color: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.55,
                    ),
                    child: Icon(
                      Icons.broken_image_outlined,
                      size: size * 0.45,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
        ),
      );
    }

    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: radius,
      ),
      child: isSvg
          ? SvgPicture.asset(
              asset,
              fit: BoxFit.contain,
              placeholderBuilder: (_) => SizedBox(
                width: size * 0.5,
                height: size * 0.5,
              ),
            )
          : Image.asset(
              asset,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => Icon(
                Icons.broken_image_outlined,
                size: size * 0.45,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
    );
  }
}
