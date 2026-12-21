import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/semester_order.dart';

/// 学期绩点趋势图数据点（已按时间正序排列）。
class SemesterGpaPoint {
  const SemesterGpaPoint({
    required this.term,
    required this.count,
    required this.credits,
    required this.gpa,
  });

  /// 完整学期名称（如 `2025-2026学年秋季学期`）
  final String term;

  /// 课程门数（含 PF 制课程）
  final int count;

  /// 参与 GPA 计算的学分合计
  final double credits;

  /// 学期 GPA（无有效课程时为 null）
  final double? gpa;
}

/// 紧凑的微型学期绩点趋势折线图。
///
/// 特点：
/// - 固定紧凑高度，不随学期数量增加而变高；
/// - 无坐标轴、网格线、图例、渐变填充及独立卡片背景；
/// - 学期较少时均匀铺满可用宽度，较多时支持横向滑动并默认定位至最新学期；
/// - 首次进入且数据就绪后从左向右绘制一次，节点与绩点数字依次淡入；
/// - 点击节点筛选该学期，再次点击取消筛选；长按查看完整学期信息。
class SemesterGpaTrendChart extends StatefulWidget {
  const SemesterGpaTrendChart({
    super.key,
    required this.points,
    required this.selectedTerm,
    required this.onSelectTerm,
    this.height = 110,
    this.minNodeWidth = 54,
    this.playIntroAnimation = true,
    this.hideScores = false,
  });

  /// 按时间正序（旧 -> 新）排列的学期数据点。
  final List<SemesterGpaPoint> points;

  /// 当前选中的学期（`'全部'` 或空字符串表示未筛选）。
  final String selectedTerm;

  /// 点击节点回调：若点击已选中项则取消筛选，由父组件决定状态更新。
  final ValueChanged<String> onSelectTerm;

  /// 图表固定高度。
  final double height;

  /// 单个学期节点的最小水平占位宽度。
  final double minNodeWidth;

  /// 是否允许播放首次绘制动画。
  final bool playIntroAnimation;

  /// 是否隐藏具体绩点数值与曲线波动。
  final bool hideScores;

  /// 将完整学期名简化为两行标签：
  /// - `2024-2025学年秋季学期` -> `24-25\n秋季`
  /// - `2024-2025学年春季学期` -> `24-25\n春季`
  /// - 国际小学期/小学期/夏季 -> `国际\n小学期`
  static String formatShortTerm(String raw) {
    final parsed = SemesterOrder.parse(raw);
    if (parsed.year < 0) return raw;
    if (parsed.termRank == 30) {
      return '国际\n小学期';
    }
    final y1 = (parsed.year % 100).toString().padLeft(2, '0');
    final y2 = ((parsed.year + 1) % 100).toString().padLeft(2, '0');
    final range = '$y1-$y2';
    final suffix = switch (parsed.termRank) {
      35 => '暑假',
      20 => '春季',
      15 => '寒假',
      10 => '秋季',
      _ => '',
    };
    return suffix.isEmpty ? range : '$range\n$suffix';
  }

  /// 将绩点映射到绘图值：1.x 与 2.x 共享同一个最低高度，保留 3.x-4.0 的清晰起伏。
  static double mapGpaToAxis(double gpa) {
    if (gpa < 3.0) return 2.5;
    return gpa.clamp(2.5, 4.0);
  }

  /// 计算稳定的纵轴上下界，避免微小绩点变化被夸大。
  static ({double min, double max}) computeYRange(
    Iterable<SemesterGpaPoint> points,
  ) {
    final values = points
        .map((p) => p.gpa)
        .whereType<double>()
        .where((v) => v.isFinite)
        .map(mapGpaToAxis)
        .toList();
    if (values.isEmpty) return (min: 2.5, max: 4.0);

    var minVal = values.reduce(math.min);
    var maxVal = values.reduce(math.max);

    // 至少保留 0.15 的上下留白，且整体跨度不小于 0.9，防止细微波动显得陡峭。
    minVal = (minVal - 0.15).clamp(2.35, 4.0);
    maxVal = (maxVal + 0.15).clamp(2.35, 4.0);

    const minSpan = 0.9;
    final span = maxVal - minVal;
    if (span < minSpan) {
      final center = (minVal + maxVal) / 2;
      minVal = (center - minSpan / 2).clamp(2.35, 4.0);
      maxVal = (minVal + minSpan).clamp(2.35, 4.0);
      if (maxVal - minVal < minSpan) {
        minVal = (maxVal - minSpan).clamp(2.35, 4.0);
      }
    }
    return (min: minVal, max: maxVal);
  }

  @override
  State<SemesterGpaTrendChart> createState() => _SemesterGpaTrendChartState();
}

class _SemesterGpaTrendChartState extends State<SemesterGpaTrendChart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _progress;
  final ScrollController _scrollController = ScrollController();

  bool _hasPlayedIntro = false;
  bool _hasAutoScrolled = false;
  bool _didCheckDisableAnimations = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
    );
    _progress = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didCheckDisableAnimations) {
      _didCheckDisableAnimations = true;
      _maybeStartIntro();
      _maybeScrollToLatest();
    }
  }

  @override
  void didUpdateWidget(covariant SemesterGpaTrendChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.points.isEmpty && widget.points.isNotEmpty) {
      _maybeStartIntro();
      _maybeScrollToLatest();
    }
  }

  void _maybeStartIntro() {
    if (_hasPlayedIntro || widget.points.isEmpty) return;
    _hasPlayedIntro = true;
    final disableAnimations =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (!widget.playIntroAnimation || disableAnimations) {
      _controller.value = 1.0;
    } else {
      _controller.forward(from: 0.0);
    }
  }

  void _maybeScrollToLatest() {
    if (_hasAutoScrolled || widget.points.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final maxExtent = _scrollController.position.maxScrollExtent;
      if (maxExtent > 0) {
        _scrollController.jumpTo(maxExtent);
      }
      _hasAutoScrolled = true;
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _showTermDetail(SemesterGpaPoint point) async {
    final cs = Theme.of(context).colorScheme;
    final gpaText = widget.hideScores
        ? '***'
        : (point.gpa == null ? '-' : point.gpa!.toStringAsFixed(2));
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppShape.overlayFill(cs),
        surfaceTintColor: Colors.transparent,
        title: Text(
          point.term,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w500,
            color: cs.onSurface,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailRow(cs, '课程数', '${point.count} 门'),
            const SizedBox(height: 8),
            _detailRow(cs, '计入学分', point.credits.toStringAsFixed(1)),
            const SizedBox(height: 8),
            _detailRow(cs, '学期绩点', gpaText, highlight: true),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              widget.onSelectTerm(point.term);
            },
            child: Text(widget.selectedTerm == point.term ? '取消筛选' : '筛选该学期'),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(
    ColorScheme cs,
    String label,
    String value, {
    bool highlight = false,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            color: cs.onSurface.withValues(alpha: .62),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: highlight ? cs.primary : cs.onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.points;
    if (points.isEmpty) {
      return SizedBox(height: widget.height);
    }

    final cs = Theme.of(context).colorScheme;
    final yRange = SemesterGpaTrendChart.computeYRange(points);

    const topPadding = 50.0; // 顶部两行学期名称 + 最高点上方绩点数字
    const bottomPadding = 10.0; // 最低点下方紧贴留白，让下方指标紧凑衔接
    final plotHeight = math.max(
      24.0,
      widget.height - topPadding - bottomPadding,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : points.length * widget.minNodeWidth;
        final nodeWidth = math.max(
          widget.minNodeWidth,
          availableWidth / points.length,
        );
        final contentWidth = nodeWidth * points.length;

        double yForGpa(double? gpa) {
          if (widget.hideScores || gpa == null || !gpa.isFinite) {
            return topPadding + plotHeight / 2;
          }
          final mapped = SemesterGpaTrendChart.mapGpaToAxis(gpa);
          final span = yRange.max - yRange.min;
          final normalized = span <= 0
              ? 0.5
              : ((mapped - yRange.min) / span).clamp(0.0, 1.0);
          return topPadding + plotHeight * (1.0 - normalized);
        }

        final nodeCenters = <Offset>[
          for (var i = 0; i < points.length; i++)
            Offset(nodeWidth * (i + 0.5), yForGpa(points[i].gpa)),
        ];

        final chartContent = SizedBox(
          width: contentWidth,
          height: widget.height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 折线与圆点绘制层（不拦截触摸）
              IgnorePointer(
                child: AnimatedBuilder(
                  animation: _progress,
                  builder: (context, _) => CustomPaint(
                    size: Size(contentWidth, widget.height),
                    painter: _TrendLinePainter(
                      points: points,
                      centers: nodeCenters,
                      progress: _progress.value,
                      selectedTerm: widget.selectedTerm,
                      hideScores: widget.hideScores,
                      lineColor: cs.primary,
                      dotColor: cs.primary,
                      surfaceColor: cs.surfaceContainerHigh,
                      mutedColor: cs.onSurface.withValues(alpha: .35),
                      textColor: cs.onSurface,
                      selectedTextColor: cs.primary,
                    ),
                  ),
                ),
              ),
              // 交互与简化学期标签层（动画期间立即可点击、长按、滑动）
              Row(
                children: [
                  for (var i = 0; i < points.length; i++)
                    _buildNodeHitTarget(
                      point: points[i],
                      width: nodeWidth,
                      height: widget.height,
                      selected: widget.selectedTerm == points[i].term,
                      cs: cs,
                    ),
                ],
              ),
            ],
          ),
        );

        final scrollable = contentWidth > availableWidth + 0.5;
        return SizedBox(
          key: const ValueKey('grades-gpa-trend-chart'),
          height: widget.height,
          width: double.infinity,
          child: scrollable
              ? SingleChildScrollView(
                  key: const ValueKey('grades-gpa-trend-scroll'),
                  controller: _scrollController,
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: chartContent,
                )
              : chartContent,
        );
      },
    );
  }

  Widget _buildNodeHitTarget({
    required SemesterGpaPoint point,
    required double width,
    required double height,
    required bool selected,
    required ColorScheme cs,
  }) {
    final shortLabel = SemesterGpaTrendChart.formatShortTerm(point.term);
    return Semantics(
      button: true,
      selected: selected,
      label: widget.hideScores
          ? '${point.term}，绩点已隐藏'
          : '${point.term}，绩点 ${point.gpa == null ? '暂无' : point.gpa!.toStringAsFixed(2)}',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('grades-trend-node-${point.term}'),
          borderRadius: AppShape.inner,
          onTap: () => widget.onSelectTerm(point.term),
          onLongPress: () => _showTermDetail(point),
          child: SizedBox(
            width: width,
            height: height,
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  shortLabel,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.18,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    color: selected
                        ? cs.primary
                        : cs.onSurface.withValues(alpha: .58),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TrendLinePainter extends CustomPainter {
  const _TrendLinePainter({
    required this.points,
    required this.centers,
    required this.progress,
    required this.selectedTerm,
    required this.hideScores,
    required this.lineColor,
    required this.dotColor,
    required this.surfaceColor,
    required this.mutedColor,
    required this.textColor,
    required this.selectedTextColor,
  });

  final List<SemesterGpaPoint> points;
  final List<Offset> centers;
  final double progress;
  final String selectedTerm;
  final bool hideScores;
  final Color lineColor;
  final Color dotColor;
  final Color surfaceColor;
  final Color mutedColor;
  final Color textColor;
  final Color selectedTextColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || centers.length != points.length) return;

    // 1. 收集有效数据节点构建折线路径
    final validIndices = <int>[
      for (var i = 0; i < points.length; i++)
        if (points[i].gpa != null && points[i].gpa!.isFinite) i,
    ];

    if (validIndices.length >= 2 && progress > 0) {
      final path = Path();
      path.moveTo(
        centers[validIndices.first].dx,
        centers[validIndices.first].dy,
      );
      for (var k = 1; k < validIndices.length; k++) {
        final pt = centers[validIndices[k]];
        path.lineTo(pt.dx, pt.dy);
      }

      final linePaint = Paint()
        ..color = lineColor.withValues(alpha: .72)
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      if (progress >= 0.999) {
        canvas.drawPath(path, linePaint);
      } else {
        final metrics = path.computeMetrics().toList();
        final totalLength = metrics.fold<double>(
          0.0,
          (sum, PathMetric m) => sum + m.length,
        );
        var remaining = totalLength * progress;
        final partialPath = Path();
        for (final metric in metrics) {
          if (remaining <= 0) break;
          final take = math.min(remaining, metric.length);
          partialPath.addPath(metric.extractPath(0, take), Offset.zero);
          remaining -= take;
        }
        canvas.drawPath(partialPath, linePaint);
      }
    }

    // 2. 绘制圆点与节点上方绩点数字（折线到达时依次淡入）
    final firstValidX = validIndices.isEmpty
        ? 0.0
        : centers[validIndices.first].dx;
    final lastValidX = validIndices.isEmpty
        ? 1.0
        : centers[validIndices.last].dx;
    final xSpan = math.max(1.0, lastValidX - firstValidX);

    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      final center = centers[i];
      final selected = selectedTerm == point.term;
      final hasGpa = point.gpa != null && point.gpa!.isFinite;

      // 计算节点淡入阈值（与折线从左到右经过节点的时间同步）
      final normalizedX = validIndices.length <= 1
          ? 0.0
          : ((center.dx - firstValidX) / xSpan).clamp(0.0, 1.0);
      final fadeStart = normalizedX * 0.85;
      final nodeOpacity = progress >= 0.999
          ? 1.0
          : ((progress - fadeStart) / 0.18).clamp(0.0, 1.0);
      if (nodeOpacity <= 0.01) continue;

      if (hasGpa) {
        if (selected) {
          canvas.drawCircle(
            center,
            7.0,
            Paint()..color = dotColor.withValues(alpha: .16 * nodeOpacity),
          );
        }
        canvas.drawCircle(
          center,
          selected ? 4.4 : 3.2,
          Paint()..color = surfaceColor.withValues(alpha: nodeOpacity),
        );
        canvas.drawCircle(
          center,
          selected ? 3.5 : 2.5,
          Paint()..color = dotColor.withValues(alpha: nodeOpacity),
        );
      } else {
        canvas.drawCircle(
          center,
          2.2,
          Paint()..color = mutedColor.withValues(alpha: nodeOpacity),
        );
      }

      final label = hideScores
          ? '***'
          : (hasGpa ? point.gpa!.toStringAsFixed(2) : '-');
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontFamily: AppTheme.sansFontFamily,
            fontSize: selected ? 11.5 : 10.5,
            fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
            color: (selected ? selectedTextColor : textColor).withValues(
              alpha: (selected ? 1.0 : 0.78) * nodeOpacity,
            ),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();

      painter.paint(
        canvas,
        Offset(center.dx - painter.width / 2, center.dy - painter.height - 6),
      );
      painter.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant _TrendLinePainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.selectedTerm != selectedTerm ||
        oldDelegate.hideScores != hideScores ||
        oldDelegate.points != points ||
        oldDelegate.lineColor != lineColor ||
        oldDelegate.textColor != textColor ||
        oldDelegate.surfaceColor != surfaceColor;
  }
}
