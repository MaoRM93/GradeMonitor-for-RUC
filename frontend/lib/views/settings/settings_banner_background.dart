import 'dart:math' as math;

import 'package:flutter/material.dart';

class SettingsBannerBackground extends StatefulWidget {
  const SettingsBannerBackground({super.key});

  @override
  State<SettingsBannerBackground> createState() =>
      _SettingsBannerBackgroundState();
}

class _SettingsBannerBackgroundState extends State<SettingsBannerBackground>
    with SingleTickerProviderStateMixin {
  late final _drift = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 48),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _drift.reset();
    } else if (!_drift.isAnimating) {
      _drift.repeat();
    }
  }

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return RepaintBoundary(
      child: ClipRect(
        child: CustomPaint(painter: _SpherePainter(scheme, _drift)),
      ),
    );
  }
}

class _SpherePainter extends CustomPainter {
  _SpherePainter(this.scheme, this.drift) : super(repaint: drift);
  final ColorScheme scheme;
  final Animation<double> drift;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(bounds, Paint()..color = scheme.surfaceContainerHigh);
    final scale = size.shortestSide;
    final phase = drift.value * 2 * math.pi;

    // 位移以横幅短边为基准，宽屏下也只移动几像素。整周期保证首尾连续。
    void sphere(double x, double y, double radius, double dx, double dy) {
      final center =
          Offset(size.width * x, size.height * y) + Offset(dx, dy) * scale;
      final r = scale * radius;
      final paint = Paint()
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * .115)
        ..shader = RadialGradient(
          center: const Alignment(-.25, -.35),
          radius: .75,
          colors: [scheme.surface, scheme.secondaryContainer],
        ).createShader(Rect.fromCircle(center: center, radius: r));
      canvas.drawCircle(center, r, paint);
    }

    sphere(
      .04,
      .63,
      .23,
      .028 * math.sin(3 * phase),
      -.04 * math.sin(4 * phase),
    );
    sphere(
      .79,
      -.15,
      .36,
      -.045 * math.sin(2 * phase),
      .025 * math.sin(3 * phase),
    );
    sphere(
      .69,
      1.17,
      .50,
      .04 * math.sin(3 * phase),
      .022 * math.sin(2 * phase),
    );
  }

  @override
  bool shouldRepaint(_SpherePainter oldDelegate) =>
      oldDelegate.scheme != scheme || oldDelegate.drift != drift;
}
