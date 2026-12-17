import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:xml/xml.dart';

class SettingsBannerBackground extends StatefulWidget {
  const SettingsBannerBackground({super.key});

  @override
  State<SettingsBannerBackground> createState() =>
      _SettingsBannerBackgroundState();
}

class _SettingsBannerBackgroundState extends State<SettingsBannerBackground> {
  late final Future<
    ({String background, List<({String svg, double blur})> spheres})
  >
  _artwork = _loadArtwork();

  static Future<
    ({String background, List<({String svg, double blur})> spheres})
  >
  _loadArtwork() async {
    final source = await rootBundle.loadString('assets/background.svg');
    final root = XmlDocument.parse(source).rootElement;
    final defs = root.getElement('defs')!;
    final gradients = defs.copy();
    gradients.children.removeWhere(
      (node) => node is XmlElement && node.name.local == 'filter',
    );
    XmlElement layer(String id) =>
        root.findElements('g').singleWhere((g) => g.getAttribute('id') == id);

    String wrap(String viewBox, String content) =>
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="$viewBox">'
        '$gradients$content</svg>';

    final spheres = [
      for (final id in ['sphere-left', 'sphere-top', 'sphere-bottom'])
        () {
          final shape = layer(id).childElements.single.copy();
          final filter = shape.getAttribute('filter')!;
          shape.removeAttribute('filter');
          final filterId = filter.substring(5, filter.length - 1);
          final blur = defs
              .findElements('filter')
              .singleWhere((element) => element.getAttribute('id') == filterId)
              .getElement('feGaussianBlur')!
              .getAttribute('stdDeviation')!;
          return (
            svg: wrap('-300 -220 600 440', '$shape'),
            blur: double.parse(blur),
          );
        }(),
    ];
    return (
      background: wrap(
        '0 0 600 440',
        layer('background').childElements.single.toXmlString(),
      ),
      spheres: spheres,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _artwork,
      builder: (context, snapshot) {
        final artwork = snapshot.data;
        if (artwork == null) return const SizedBox.expand();
        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            final scale = math.max(width / 600, height / 440);
            final artworkWidth = 600 * scale;
            final artworkHeight = 440 * scale;
            final verticalOverflow = artworkHeight - height;
            final origin = Offset(
              (width - artworkWidth) / 2,
              -verticalOverflow / 2 + math.min(12.0, verticalOverflow / 2),
            );
            const centers = [
              Offset(24, 275),
              Offset(475, -79),
              Offset(393, 467),
            ];
            return Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: origin.dx,
                  top: origin.dy,
                  width: artworkWidth,
                  height: artworkHeight,
                  child: SvgPicture.string(artwork.background),
                ),
                for (var i = 0; i < centers.length; i++)
                  Positioned(
                    left: origin.dx + (centers[i].dx - 300) * scale,
                    top: origin.dy + (centers[i].dy - 220) * scale,
                    width: artworkWidth,
                    height: artworkHeight,
                    child: ImageFiltered(
                      imageFilter: ui.ImageFilter.blur(
                        sigmaX: artwork.spheres[i].blur * scale,
                        sigmaY: artwork.spheres[i].blur * scale,
                        tileMode: TileMode.decal,
                      ),
                      child: SvgPicture.string(artwork.spheres[i].svg),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}
