import 'package:flutter/material.dart';

class SettingsBannerBackground extends StatelessWidget {
  const SettingsBannerBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRect(
      child: CustomPaint(painter: _SpherePainter(scheme)),
    );
  }
}

class _SpherePainter extends CustomPainter {
  const _SpherePainter(this.scheme);
  final ColorScheme scheme;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final tone = scheme.primary;
    canvas.drawRect(bounds, Paint()..shader = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color.lerp(scheme.surface, tone, .13)!, scheme.surface],
    ).createShader(bounds));
    final scale = size.shortestSide;
    void sphere(double x, double y, double radius) {
      final center = Offset(size.width * x, size.height * y);
      final r = scale * radius;
      final paint = Paint()
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * .055)
        ..shader = RadialGradient(
          center: const Alignment(-.25, -.35),
          radius: .75,
          colors: [
            Color.lerp(scheme.surface, scheme.primaryContainer, .65)!,
            Color.lerp(scheme.surface, tone, .58)!,
          ],
        ).createShader(Rect.fromCircle(center: center, radius: r));
      canvas.drawCircle(center, r, paint);
    }
    sphere(.04, .63, .29);
    sphere(.79, -.20, .46);
    sphere(.65, 1.13, .45);
  }

  @override
  bool shouldRepaint(_SpherePainter oldDelegate) => oldDelegate.scheme != scheme;
}
