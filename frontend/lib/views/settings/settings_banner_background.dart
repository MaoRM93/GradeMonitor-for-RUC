import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

class SettingsBannerBackground extends StatelessWidget {
  const SettingsBannerBackground({super.key});

  static String _pickAsset(BuildContext context) {
    final theme = Theme.of(context);
    final mode = theme.brightness == Brightness.dark ? 'night' : 'light';
    final hue = HSLColor.fromColor(theme.colorScheme.primary).hue;
    double dist(double target) {
      final d = (hue - target).abs();
      return d > 180 ? 360 - d : d;
    }

    final dRed = dist(0);
    final dGreen = dist(120);
    final dBlue = dist(240);
    final color = (dRed <= dGreen && dRed <= dBlue)
        ? 'red'
        : (dGreen <= dBlue ? 'green' : 'blue');
    return 'assets/background_${mode}_$color.svg';
  }

  @override
  Widget build(BuildContext context) {
    final asset = _pickAsset(context);
    return SvgPicture.asset(
      asset,
      key: ValueKey(asset),
      fit: BoxFit.fill,
    );
  }
}
