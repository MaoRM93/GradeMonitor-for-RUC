/// 滚动驱动的连续折叠式顶部导航栏（仅用于移动端一级页面）。
///
/// 通过单一标题与单一操作按钮组在 [shrinkOffset] 上的连续插值实现：
/// - 无双标题透明度切换；
/// - 无阈值跳变；
/// - 停止滚动时停留在当前进度；
/// - 背景模糊与不透明度随折叠进度渐入，展开态保持透明无边框。
library;

import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/material.dart';

class CollapsingTopBarDelegate extends SliverPersistentHeaderDelegate {
  const CollapsingTopBarDelegate({
    required this.title,
    required this.topInset,
    required this.backgroundColor,
    required this.titleColor,
    this.horizontalPadding = 16.0,
    this.expandedHeight = 64.0,
    this.collapsedHeight = 48.0,
    this.expandedFontSize = 26.0,
    this.collapsedFontSize = 18.0,
    this.expandedBottomOffset = 10.0,
    this.titleTrailing,
    this.trailing,
    this.revisionKey,
  });

  final String title;
  final double topInset;
  final Color backgroundColor;
  final Color titleColor;
  final double horizontalPadding;
  final double expandedHeight;
  final double collapsedHeight;
  final double expandedFontSize;
  final double collapsedFontSize;
  final double expandedBottomOffset;

  /// 紧跟在标题右侧的辅助元素（如课程指引按钮、演示徽章）。
  final Widget? titleTrailing;

  /// 右侧功能按钮组。
  final Widget? trailing;

  /// 外部状态变更标记，用于触发 [shouldRebuild]（如隐藏成绩状态切换、加载中）。
  final Object? revisionKey;

  @override
  double get maxExtent => topInset + expandedHeight;

  @override
  double get minExtent => topInset + collapsedHeight;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final range = (maxExtent - minExtent).clamp(1.0, double.infinity);
    final t = (shrinkOffset / range).clamp(0.0, 1.0);
    final currentHeight = (maxExtent - shrinkOffset).clamp(
      minExtent,
      maxExtent,
    );

    final blurSigma = lerpDouble(0.0, 16.0, t)!;
    final bgAlpha = lerpDouble(0.0, 0.86, t)!;

    final titleScale = lerpDouble(
      1.0,
      collapsedFontSize / expandedFontSize,
      t,
    )!;
    final trailingScale = lerpDouble(1.0, 0.90, t)!;

    const rowHeight = 42.0;
    final expandedCenterY =
        currentHeight - expandedBottomOffset - rowHeight / 2;
    final collapsedCenterY = topInset + collapsedHeight / 2;
    final centerY = lerpDouble(expandedCenterY, collapsedCenterY, t)!;

    final headerContent = SizedBox(
      height: currentHeight,
      width: double.infinity,
      child: ColoredBox(
        color: backgroundColor.withValues(alpha: bgAlpha),
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: horizontalPadding,
              right: horizontalPadding,
              top: centerY - rowHeight / 2,
              height: rowHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Transform.scale(
                        scale: titleScale,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: expandedFontSize,
                                  fontWeight: FontWeight.w500,
                                  height: 1.15,
                                  color: titleColor,
                                ),
                              ),
                            ),
                            if (titleTrailing != null) titleTrailing!,
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 8),
                    Transform.scale(
                      scale: trailingScale,
                      alignment: Alignment.centerRight,
                      child: trailing!,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (blurSigma <= 0.1) {
      return ClipRect(child: headerContent);
    }
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: headerContent,
      ),
    );
  }

  @override
  bool shouldRebuild(covariant CollapsingTopBarDelegate oldDelegate) {
    return oldDelegate.title != title ||
        oldDelegate.topInset != topInset ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.titleColor != titleColor ||
        oldDelegate.horizontalPadding != horizontalPadding ||
        oldDelegate.expandedHeight != expandedHeight ||
        oldDelegate.collapsedHeight != collapsedHeight ||
        oldDelegate.expandedFontSize != expandedFontSize ||
        oldDelegate.collapsedFontSize != collapsedFontSize ||
        oldDelegate.expandedBottomOffset != expandedBottomOffset ||
        oldDelegate.revisionKey != revisionKey ||
        (oldDelegate.titleTrailing == null) != (titleTrailing == null) ||
        (oldDelegate.trailing == null) != (trailing == null);
  }
}

/// 紧贴在 [CollapsingTopBarDelegate] 下方的固定分段栏委托。
class PinnedSegmentBarDelegate extends SliverPersistentHeaderDelegate {
  const PinnedSegmentBarDelegate({
    required this.height,
    required this.backgroundColor,
    required this.child,
    this.revisionKey,
  });

  final double height;
  final Color backgroundColor;
  final Widget child;
  final Object? revisionKey;

  @override
  double get maxExtent => height;

  @override
  double get minExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final bgColor = overlapsContent
        ? backgroundColor.withValues(alpha: 0.86)
        : Colors.transparent;
    final content = SizedBox(
      height: height,
      width: double.infinity,
      child: ColoredBox(color: bgColor, child: child),
    );
    if (!overlapsContent) return content;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: content,
      ),
    );
  }

  @override
  bool shouldRebuild(covariant PinnedSegmentBarDelegate oldDelegate) {
    return oldDelegate.height != height ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.revisionKey != revisionKey ||
        oldDelegate.child != child;
  }
}
