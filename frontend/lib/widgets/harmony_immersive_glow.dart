library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Approximate material level for the glow surface.
///
/// These names follow the public HDS material wording. The implementation is
/// Flutter-native and does not bind to HarmonyOS system material APIs.
enum HarmonyGlowMaterialLevel { adaptive, exquisite, gentle, smooth }

/// Multipliers for tuning the simulated material without changing its level.
@immutable
class HarmonyGlowEffectTuning {
  const HarmonyGlowEffectTuning({
    this.blurScale = 1,
    this.surfaceScale = 1,
    this.glowScale = 1,
    this.shadowScale = 1,
    this.specularScale = 1,
    this.elasticScale = 1,
    this.scatterScale = 0,
  }) : assert(blurScale >= 0),
       assert(surfaceScale >= 0),
       assert(glowScale >= 0),
       assert(shadowScale >= 0),
       assert(specularScale >= 0),
       assert(elasticScale >= 0),
       assert(scatterScale >= 0);

  final double blurScale;
  final double surfaceScale;
  final double glowScale;
  final double shadowScale;
  final double specularScale;
  final double elasticScale;
  final double scatterScale;

  HarmonyGlowEffectTuning copyWith({
    double? blurScale,
    double? surfaceScale,
    double? glowScale,
    double? shadowScale,
    double? specularScale,
    double? elasticScale,
    double? scatterScale,
  }) {
    return HarmonyGlowEffectTuning(
      blurScale: blurScale ?? this.blurScale,
      surfaceScale: surfaceScale ?? this.surfaceScale,
      glowScale: glowScale ?? this.glowScale,
      shadowScale: shadowScale ?? this.shadowScale,
      specularScale: specularScale ?? this.specularScale,
      elasticScale: elasticScale ?? this.elasticScale,
      scatterScale: scatterScale ?? this.scatterScale,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is HarmonyGlowEffectTuning &&
            other.blurScale == blurScale &&
            other.surfaceScale == surfaceScale &&
            other.glowScale == glowScale &&
            other.shadowScale == shadowScale &&
            other.specularScale == specularScale &&
            other.elasticScale == elasticScale &&
            other.scatterScale == scatterScale;
  }

  @override
  int get hashCode => Object.hash(
    blurScale,
    surfaceScale,
    glowScale,
    shadowScale,
    specularScale,
    elasticScale,
    scatterScale,
  );
}

/// Chooses a material level from host-side capability detection.
///
/// HarmonyOS ArkUI exposes getSystemMaterialTypes(). A portable Flutter package
/// cannot query that API directly, so apps can pass their detected result here
/// and feed the returned level into [HarmonyGlowMaterial.materialLevel] or
/// [HarmonyImmersiveGlowNavigationBar.materialLevel].
HarmonyGlowMaterialLevel harmonyGlowLevelForCapability({
  required bool supportsImmersiveMaterial,
  bool preferExquisite = true,
}) {
  if (!supportsImmersiveMaterial) {
    return HarmonyGlowMaterialLevel.smooth;
  }
  return preferExquisite
      ? HarmonyGlowMaterialLevel.exquisite
      : HarmonyGlowMaterialLevel.gentle;
}

extension on HarmonyGlowMaterialLevel {
  HarmonyGlowMaterialLevel resolve(BuildContext context) {
    if (this != HarmonyGlowMaterialLevel.adaptive) {
      return this;
    }

    return MediaQuery.disableAnimationsOf(context)
        ? HarmonyGlowMaterialLevel.smooth
        : HarmonyGlowMaterialLevel.gentle;
  }

  double get blurSigma {
    switch (this) {
      case HarmonyGlowMaterialLevel.adaptive:
      case HarmonyGlowMaterialLevel.gentle:
        return 22;
      case HarmonyGlowMaterialLevel.exquisite:
        return 34;
      case HarmonyGlowMaterialLevel.smooth:
        return 8;
    }
  }

  double get fillOpacity {
    switch (this) {
      case HarmonyGlowMaterialLevel.adaptive:
      case HarmonyGlowMaterialLevel.gentle:
        return .3;
      case HarmonyGlowMaterialLevel.exquisite:
        return .13;
      case HarmonyGlowMaterialLevel.smooth:
        return .58;
    }
  }

  double get glowOpacity {
    switch (this) {
      case HarmonyGlowMaterialLevel.adaptive:
      case HarmonyGlowMaterialLevel.gentle:
        return .28;
      case HarmonyGlowMaterialLevel.exquisite:
        return .34;
      case HarmonyGlowMaterialLevel.smooth:
        return .05;
    }
  }

  double get shadowOpacity {
    switch (this) {
      case HarmonyGlowMaterialLevel.adaptive:
      case HarmonyGlowMaterialLevel.gentle:
        return .16;
      case HarmonyGlowMaterialLevel.exquisite:
        return .24;
      case HarmonyGlowMaterialLevel.smooth:
        return .08;
    }
  }

  double get specularOpacity {
    switch (this) {
      case HarmonyGlowMaterialLevel.adaptive:
      case HarmonyGlowMaterialLevel.gentle:
        return .38;
      case HarmonyGlowMaterialLevel.exquisite:
        return .48;
      case HarmonyGlowMaterialLevel.smooth:
        return .12;
    }
  }

  double get scatterOpacity {
    switch (this) {
      case HarmonyGlowMaterialLevel.adaptive:
      case HarmonyGlowMaterialLevel.gentle:
        return .9;
      case HarmonyGlowMaterialLevel.exquisite:
        return .48;
      case HarmonyGlowMaterialLevel.smooth:
        return .08;
    }
  }
}

/// Color recipe used by [HarmonyGlowMaterial] and
/// [HarmonyImmersiveGlowNavigationBar].
@immutable
class HarmonyGlowPalette {
  const HarmonyGlowPalette({
    this.surfaceTint = Colors.white,
    this.edgeHighlight = const Color(0xE6FFFFFF),
    this.edgeShadow = const Color(0x24000000),
    this.activeColor = const Color(0xFF1476FF),
    this.inactiveColor = const Color(0xFF15171A),
    this.glowColors = const <Color>[
      Color(0xFF72E3C0),
      Color(0xFF7C8DF7),
      Color(0xFFFFC178),
    ],
  });

  /// The translucent base color of the material sheet.
  final Color surfaceTint;

  /// Light stroke painted on the upper and outer edges.
  final Color edgeHighlight;

  /// Subtle lower edge and drop shadow color.
  final Color edgeShadow;

  /// Selected icon and label color.
  final Color activeColor;

  /// Unselected icon and label color.
  final Color inactiveColor;

  /// Light pools blended behind the material.
  final List<Color> glowColors;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is HarmonyGlowPalette &&
            other.surfaceTint == surfaceTint &&
            other.edgeHighlight == edgeHighlight &&
            other.edgeShadow == edgeShadow &&
            other.activeColor == activeColor &&
            other.inactiveColor == inactiveColor &&
            listEquals(other.glowColors, glowColors);
  }

  @override
  int get hashCode => Object.hash(
    surfaceTint,
    edgeHighlight,
    edgeShadow,
    activeColor,
    inactiveColor,
    Object.hashAll(glowColors),
  );
}

/// One item in [HarmonyImmersiveGlowNavigationBar].
@immutable
class HarmonyGlowNavigationItem {
  const HarmonyGlowNavigationItem({
    required this.icon,
    required this.label,
    this.activeIcon,
    this.tooltip,
  });

  final Widget icon;
  final Widget? activeIcon;
  final String label;
  final String? tooltip;
}

/// A reusable translucent material that simulates HDS-style immersive light.
///
/// Place it above colorful or image content. The widget samples the background
/// with [BackdropFilter], then paints soft light pools and edge highlights.
class HarmonyGlowMaterial extends StatelessWidget {
  const HarmonyGlowMaterial({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(28)),
    this.palette = const HarmonyGlowPalette(),
    this.materialLevel = HarmonyGlowMaterialLevel.adaptive,
    this.effectTuning = const HarmonyGlowEffectTuning(),
    this.padding = EdgeInsets.zero,
    this.glowAlignment = Alignment.center,
    this.animationValue = 0,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final HarmonyGlowPalette palette;
  final HarmonyGlowMaterialLevel materialLevel;
  final HarmonyGlowEffectTuning effectTuning;
  final EdgeInsetsGeometry padding;

  /// The center of the most intense light pool.
  final Alignment glowAlignment;

  /// A normalized value used to move the inner specular highlight.
  final double animationValue;

  @override
  Widget build(BuildContext context) {
    final effectiveBorderRadius = borderRadius.resolve(
      Directionality.of(context),
    );
    final effectiveLevel = materialLevel.resolve(context);
    final effectiveAnimationValue = MediaQuery.disableAnimationsOf(context)
        ? 1.0
        : animationValue;
    final blurScale = effectTuning.blurScale.clamp(0.0, double.infinity);
    final shadowScale = effectTuning.shadowScale.clamp(0.0, double.infinity);
    final blurSigma = effectiveLevel.blurSigma * blurScale;
    final scatterIntensity =
        (effectiveLevel.scatterOpacity * effectTuning.scatterScale).clamp(
          0.0,
          2.0,
        );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: effectiveBorderRadius,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: palette.edgeShadow.withValues(
              alpha: (effectiveLevel.shadowOpacity * shadowScale).clamp(0, 1),
            ),
            blurRadius: effectiveLevel == HarmonyGlowMaterialLevel.smooth
                ? 12 * shadowScale
                : 24 * shadowScale,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: effectiveBorderRadius,
        child: Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
                child: const SizedBox.expand(),
              ),
            ),
            if (scatterIntensity > 0)
              Positioned.fill(
                child: _HarmonyBackdropScatter(
                  borderRadius: effectiveBorderRadius,
                  intensity: scatterIntensity,
                  blurSigma: blurSigma,
                  glowAlignment: glowAlignment,
                  animationValue: effectiveAnimationValue,
                ),
              ),
            CustomPaint(
              painter: _HarmonyGlowMaterialPainter(
                borderRadius: effectiveBorderRadius,
                palette: palette,
                materialLevel: effectiveLevel,
                effectTuning: effectTuning,
                glowAlignment: glowAlignment,
                animationValue: effectiveAnimationValue,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Padding(padding: padding, child: child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HarmonyBackdropScatter extends StatelessWidget {
  const _HarmonyBackdropScatter({
    required this.borderRadius,
    required this.intensity,
    required this.blurSigma,
    required this.glowAlignment,
    required this.animationValue,
  });

  final BorderRadius borderRadius;
  final double intensity;
  final double blurSigma;
  final Alignment glowAlignment;
  final double animationValue;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 0,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 0,
        );
        if (size.isEmpty) {
          return const SizedBox.shrink();
        }

        final clamped = intensity.clamp(0.0, 2.0);
        final center = glowAlignment.alongSize(size);
        final drift = math.sin(animationValue * math.pi * 2) * 2.5 * clamped;
        final sigmaX = (blurSigma * (.65 + clamped * .32)).clamp(0.0, 42.0);
        final sigmaY = (blurSigma * (.18 + clamped * .08)).clamp(0.0, 16.0);

        return ClipRRect(
          borderRadius: borderRadius,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              _FilteredBackdrop(
                filter: ImageFilter.matrix(
                  _centerScaleMatrix(
                    size,
                    scaleX: 1 + .035 * clamped,
                    scaleY: 1 + .012 * clamped,
                    translateX: (center.dx - size.width / 2) * .018 * clamped,
                    translateY: (center.dy - size.height / 2) * .01 * clamped,
                  ),
                  filterQuality: FilterQuality.medium,
                ),
                tintOpacity: .028 * clamped,
              ),
              Transform.translate(
                offset: Offset(-9 * clamped + drift, 0),
                child: _FilteredBackdrop(
                  filter: ImageFilter.blur(sigmaX: sigmaX, sigmaY: sigmaY),
                  tintOpacity: .018 * clamped,
                ),
              ),
              Transform.translate(
                offset: Offset(9 * clamped + drift, 0),
                child: _FilteredBackdrop(
                  filter: ImageFilter.blur(
                    sigmaX: sigmaX * .78,
                    sigmaY: sigmaY * .9,
                  ),
                  tintOpacity: .014 * clamped,
                ),
              ),
              CustomPaint(
                painter: _ScatterVeilPainter(
                  intensity: clamped,
                  glowAlignment: glowAlignment,
                  animationValue: animationValue,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static Float64List _centerScaleMatrix(
    Size size, {
    required double scaleX,
    required double scaleY,
    required double translateX,
    required double translateY,
  }) {
    final tx = size.width * (1 - scaleX) / 2 + translateX;
    final ty = size.height * (1 - scaleY) / 2 + translateY;
    return Float64List.fromList(<double>[
      scaleX,
      0,
      0,
      0,
      0,
      scaleY,
      0,
      0,
      0,
      0,
      1,
      0,
      tx,
      ty,
      0,
      1,
    ]);
  }
}

class _FilteredBackdrop extends StatelessWidget {
  const _FilteredBackdrop({required this.filter, required this.tintOpacity});

  final ImageFilter filter;
  final double tintOpacity;

  @override
  Widget build(BuildContext context) {
    return BackdropFilter(
      filter: filter,
      child: ColoredBox(
        color: Colors.white.withValues(alpha: tintOpacity.clamp(0.0, 1.0)),
      ),
    );
  }
}

class _ScatterVeilPainter extends CustomPainter {
  const _ScatterVeilPainter({
    required this.intensity,
    required this.glowAlignment,
    required this.animationValue,
  });

  final double intensity;
  final Alignment glowAlignment;
  final double animationValue;

  @override
  void paint(Canvas canvas, Size size) {
    final center = glowAlignment.alongSize(size);
    final phase = math.sin(animationValue * math.pi * 2);
    final bands = <double>[.18, .42, .64, .82];
    for (var i = 0; i < bands.length; i++) {
      final x = size.width * bands[i] + phase * (i.isEven ? 4 : -3);
      final rect = Rect.fromCenter(
        center: Offset(x, center.dy),
        width: size.width * (.16 + intensity * .045),
        height: size.height * 1.35,
      );
      canvas.drawOval(
        rect,
        Paint()
          ..shader = RadialGradient(
            colors: <Color>[
              Colors.white.withValues(alpha: .08 * intensity),
              Colors.white.withValues(alpha: .024 * intensity),
              Colors.transparent,
            ],
            stops: const <double>[0, .45, 1],
          ).createShader(rect)
          ..blendMode = BlendMode.screen,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ScatterVeilPainter oldDelegate) {
    return oldDelegate.intensity != intensity ||
        oldDelegate.glowAlignment != glowAlignment ||
        oldDelegate.animationValue != animationValue;
  }
}

/// A floating bottom navigation bar with HDS-inspired immersive light.
class HarmonyImmersiveGlowNavigationBar extends StatefulWidget {
  const HarmonyImmersiveGlowNavigationBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
    this.palette = const HarmonyGlowPalette(),
    this.materialLevel = HarmonyGlowMaterialLevel.adaptive,
    this.effectTuning = const HarmonyGlowEffectTuning(),
    this.height = 72,
    this.widthFactor = .86,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 28),
    this.borderRadius = const BorderRadius.all(Radius.circular(32)),
    this.iconSize = 28,
    this.labelStyle,
    this.showLabels = true,
    this.includeBottomSafeArea = true,
    this.enableInteractionEffect = true,
    this.interactionFadeDuration = const Duration(milliseconds: 260),
    this.animationDuration = const Duration(milliseconds: 360),
    this.curve = Curves.easeOutCubic,
  }) : assert(items.length >= 2),
       assert(currentIndex >= 0),
       assert(currentIndex < items.length),
       assert(widthFactor == null || widthFactor > 0 && widthFactor <= 1);

  final List<HarmonyGlowNavigationItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final HarmonyGlowPalette palette;
  final HarmonyGlowMaterialLevel materialLevel;
  final HarmonyGlowEffectTuning effectTuning;
  final double height;
  final double? widthFactor;
  final EdgeInsetsGeometry margin;
  final BorderRadius borderRadius;
  final double iconSize;
  final TextStyle? labelStyle;
  final bool showLabels;
  final bool includeBottomSafeArea;
  final bool enableInteractionEffect;
  final Duration interactionFadeDuration;
  final Duration animationDuration;
  final Curve curve;

  @override
  State<HarmonyImmersiveGlowNavigationBar> createState() =>
      _HarmonyImmersiveGlowNavigationBarState();
}

class _HarmonyImmersiveGlowNavigationBarState
    extends State<HarmonyImmersiveGlowNavigationBar>
    with TickerProviderStateMixin {
  final GlobalKey _barKey = GlobalKey();
  late final AnimationController _controller;
  late final AnimationController _interactionController;
  late final Ticker _elasticTicker;
  late Animation<double> _indexAnimation;
  late double _selectedIndex;
  Alignment _targetInteractionAlignment = Alignment.center;
  Alignment _springInteractionAlignment = Alignment.center;
  Offset _springVelocity = Offset.zero;
  Offset _targetElasticPull = Offset.zero;
  Offset _elasticPull = Offset.zero;
  Offset _elasticPullVelocity = Offset.zero;
  Offset? _pointerDownLocal;
  bool _isPointerActive = false;
  int? _pressedIndex;
  Duration? _lastElasticElapsed;

  @override
  void initState() {
    super.initState();
    _selectedIndex = widget.currentIndex.toDouble();
    _controller = AnimationController(
      vsync: this,
      duration: widget.animationDuration,
    )..value = 1;
    _interactionController = AnimationController(
      vsync: this,
      duration: widget.interactionFadeDuration,
    );
    _elasticTicker = createTicker(_tickElasticAlignment);
    _indexAnimation = AlwaysStoppedAnimation<double>(_selectedIndex);
  }

  @override
  void didUpdateWidget(covariant HarmonyImmersiveGlowNavigationBar oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.animationDuration != widget.animationDuration) {
      _controller.duration = widget.animationDuration;
    }
    if (oldWidget.interactionFadeDuration != widget.interactionFadeDuration) {
      _interactionController.duration = widget.interactionFadeDuration;
    }

    if (oldWidget.currentIndex != widget.currentIndex) {
      final beginIndex = _indexAnimation.value.clamp(
        0.0,
        (widget.items.length - 1).toDouble(),
      );
      _indexAnimation = Tween<double>(
        begin: beginIndex,
        end: widget.currentIndex.toDouble(),
      ).animate(CurvedAnimation(parent: _controller, curve: widget.curve));
      _selectedIndex = widget.currentIndex.toDouble();
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _elasticTicker.dispose();
    _controller.dispose();
    _interactionController.dispose();
    super.dispose();
  }

  void _tickElasticAlignment(Duration elapsed) {
    final previousElapsed = _lastElasticElapsed;
    _lastElasticElapsed = elapsed;
    if (previousElapsed == null) {
      return;
    }

    final dt = ((elapsed - previousElapsed).inMicroseconds / 1000000).clamp(
      .001,
      .032,
    );
    final elasticScale = widget.effectTuning.elasticScale.clamp(.0, 2.5);
    final stiffness = 68.0 + elasticScale * 24.0;
    final damping = 14.0 + (1.0 - elasticScale.clamp(0, 1)) * 4.0;
    final target = Offset(
      _targetInteractionAlignment.x,
      _targetInteractionAlignment.y,
    );
    final current = Offset(
      _springInteractionAlignment.x,
      _springInteractionAlignment.y,
    );
    final acceleration = (target - current) * stiffness;
    final dampingFactor = math.exp(-damping * dt);
    final nextVelocity = (_springVelocity + acceleration * dt) * dampingFactor;
    final next = current + nextVelocity * dt;
    final pullAcceleration = (_targetElasticPull - _elasticPull) * stiffness;
    final nextPullVelocity =
        (_elasticPullVelocity + pullAcceleration * dt) * dampingFactor;
    final nextPull = _elasticPull + nextPullVelocity * dt;

    setState(() {
      _springVelocity = nextVelocity;
      _springInteractionAlignment = Alignment(
        next.dx.clamp(-1.12, 1.12),
        next.dy.clamp(-1.12, 1.12),
      );
      _elasticPullVelocity = nextPullVelocity;
      _elasticPull = Offset(
        nextPull.dx.clamp(-.24, .24),
        nextPull.dy.clamp(-.18, .18),
      );
    });

    final distance = (target - next).distance;
    if (_interactionController.isDismissed &&
        distance < .003 &&
        nextVelocity.distance < .01 &&
        _targetElasticPull.distance < .001 &&
        nextPull.distance < .001 &&
        nextPullVelocity.distance < .01) {
      _elasticTicker.stop();
      _lastElasticElapsed = null;
      _springVelocity = Offset.zero;
      _elasticPullVelocity = Offset.zero;
      _elasticPull = Offset.zero;
    }
  }

  void _ensureElasticTicker() {
    if (!_elasticTicker.isActive) {
      _lastElasticElapsed = null;
      _elasticTicker.start();
    }
  }

  int _itemIndexForLocalPosition(Offset local, Size size) {
    final itemWidth = size.width / widget.items.length;
    return (local.dx / itemWidth).floor().clamp(0, widget.items.length - 1);
  }

  RenderBox? _barRenderBox() {
    final renderObject = _barKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject;
    }
    return null;
  }

  Offset _dragPullForLocalPosition(Offset local, Size size) {
    final downLocal = _pointerDownLocal ?? local;
    final rawDrag = Offset(
      (local.dx - downLocal.dx) / size.width * 2,
      (local.dy - downLocal.dy) / size.height * 2,
    );
    final dragPull = Offset(
      rawDrag.dx.sign * (1 - math.exp(-rawDrag.dx.abs() * 2.4)) * .16,
      rawDrag.dy.sign * (1 - math.exp(-rawDrag.dy.abs() * 2.0)) * .11,
    );

    final rawX = local.dx / size.width * 2 - 1;
    final edgeDistance = (rawX.abs() - .72).clamp(0.0, 1.2);
    final edgePull = Offset(
      rawX.sign * (1 - math.exp(-edgeDistance * 2.8)) * .07,
      0,
    );
    return dragPull + edgePull;
  }

  Offset _tapPullForLocalPosition(Offset local, Size size) {
    final index = _itemIndexForLocalPosition(local, size);
    final lastIndex = widget.items.length - 1;
    if (index == 0) {
      return const Offset(-.055, .012);
    }
    if (index == lastIndex) {
      return const Offset(.055, .012);
    }
    return const Offset(0, .035);
  }

  void _beginInteraction(PointerDownEvent event) {
    if (!widget.enableInteractionEffect) {
      return;
    }

    final renderObject = _barRenderBox();
    if (renderObject == null) {
      return;
    }

    final local = renderObject.globalToLocal(event.position);
    final size = renderObject.size;
    final rawX = local.dx / size.width * 2 - 1;
    final rawY = local.dy / size.height * 2 - 1;
    final x = rawX.clamp(-1.0, 1.0);
    final y = rawY.clamp(-1.0, 1.0);

    setState(() {
      _isPointerActive = true;
      _pointerDownLocal = local;
      _pressedIndex = _itemIndexForLocalPosition(local, size);
      _targetInteractionAlignment = Alignment(x, y);
      _targetElasticPull = _tapPullForLocalPosition(local, size);
    });
    _ensureElasticTicker();
    _interactionController.forward(from: 0);
  }

  void _updateInteraction(PointerMoveEvent event) {
    if (!widget.enableInteractionEffect || !_isPointerActive) {
      return;
    }

    final renderObject = _barRenderBox();
    if (renderObject == null) {
      return;
    }

    final local = renderObject.globalToLocal(event.position);
    final size = renderObject.size;
    final rawX = local.dx / size.width * 2 - 1;
    final rawY = local.dy / size.height * 2 - 1;
    final x = rawX.clamp(-1.0, 1.0);
    final y = rawY.clamp(-1.0, 1.0);
    final downLocal = _pointerDownLocal ?? local;
    final dragDistance = (local - downLocal).distance;
    final isDraggingInteraction = dragDistance > 8;

    setState(() {
      _targetInteractionAlignment = Alignment(x, y);
      _targetElasticPull = _dragPullForLocalPosition(local, size);
      _pressedIndex = isDraggingInteraction
          ? null
          : _itemIndexForLocalPosition(local, size);
    });
    _ensureElasticTicker();
  }

  void _endInteraction() {
    if (widget.enableInteractionEffect) {
      setState(() {
        _isPointerActive = false;
        _pointerDownLocal = null;
        _pressedIndex = null;
      });
      _interactionController.reverse();
      _targetInteractionAlignment = _springInteractionAlignment;
      _targetElasticPull = Offset.zero;
      _ensureElasticTicker();
    }
  }

  @override
  Widget build(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    final bottomPadding = widget.includeBottomSafeArea
        ? MediaQuery.paddingOf(context).bottom
        : 0.0;

    return Padding(
      padding: widget.margin.add(EdgeInsets.only(bottom: bottomPadding)),
      child: FractionallySizedBox(
        widthFactor: widget.widthFactor,
        child: SizedBox(
          key: _barKey,
          height: widget.height,
          child: Listener(
            onPointerDown: _beginInteraction,
            onPointerMove: _updateInteraction,
            onPointerUp: (_) => _endInteraction(),
            onPointerCancel: (_) => _endInteraction(),
            child: AnimatedBuilder(
              animation: Listenable.merge(<Listenable>[
                _controller,
                _interactionController,
              ]),
              builder: (context, child) {
                final visualIndex = _indexAnimation.value
                    .clamp(0, widget.items.length - 1)
                    .toDouble();
                final glowX = widget.items.length == 1
                    ? 0.0
                    : (visualIndex / (widget.items.length - 1)) * 2 - 1;
                final baseAlignment = Alignment(glowX, .08);
                final interactionProgress = _interactionController.value;
                final effectiveLevel = widget.materialLevel.resolve(context);
                final pointerAlignment =
                    Alignment.lerp(
                      baseAlignment,
                      _springInteractionAlignment,
                      interactionProgress,
                    ) ??
                    baseAlignment;
                final stretchEnergy =
                    (_springVelocity.distance * .04 * interactionProgress)
                        .clamp(0.0, 1.0);
                final elasticScale = widget.effectTuning.elasticScale.clamp(
                  .0,
                  2.5,
                );
                final pull = _elasticPull * elasticScale;
                final horizontalEnergy = pull.dx.abs().clamp(0.0, 1.0);
                final verticalEnergy = pull.dy.abs().clamp(0.0, 1.0);
                final pullEnergy = pull.distance.clamp(0.0, 1.0);
                const stretchAlignment = Alignment.center;
                final stretchX =
                    1 + horizontalEnergy * .34 + verticalEnergy * .035;
                final stretchY =
                    1 + verticalEnergy * .24 - horizontalEnergy * .025;
                final elasticNudge = Offset(
                  pull.dx * 10,
                  pull.dy * 7 +
                      _springVelocity.dy *
                          .025 *
                          interactionProgress *
                          elasticScale,
                );

                return Transform.translate(
                  offset: elasticNudge,
                  child: Transform.scale(
                    alignment: stretchAlignment,
                    scaleX: stretchX,
                    scaleY: stretchY,
                    child: HarmonyGlowMaterial(
                      borderRadius: widget.borderRadius,
                      palette: widget.palette,
                      materialLevel: effectiveLevel,
                      effectTuning: widget.effectTuning,
                      glowAlignment: pointerAlignment,
                      animationValue: .5 + interactionProgress * .5,
                      child: CustomPaint(
                        painter: _NavigationGlowPainter(
                          itemCount: widget.items.length,
                          visualIndex: visualIndex,
                          palette: widget.palette,
                          materialLevel: effectiveLevel,
                          effectTuning: widget.effectTuning,
                          interactionAlignment: pointerAlignment,
                          targetInteractionAlignment:
                              _targetInteractionAlignment,
                          interactionProgress: interactionProgress,
                          elasticEnergy: math.max(stretchEnergy, pullEnergy),
                          elasticPull: pull,
                          progress: _controller.value,
                        ),
                        child: child,
                      ),
                    ),
                  ),
                );
              },
              child: Row(
                children: List<Widget>.generate(widget.items.length, (index) {
                  return Expanded(
                    child: _NavigationButton(
                      item: widget.items[index],
                      selected: index == widget.currentIndex,
                      pressed: index == _pressedIndex,
                      onTap: () => widget.onTap(index),
                      palette: widget.palette,
                      iconSize: widget.iconSize,
                      labelStyle: widget.labelStyle,
                      showLabel: widget.showLabels,
                      textScaler: textScaler,
                    ),
                  );
                }),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavigationButton extends StatelessWidget {
  const _NavigationButton({
    required this.item,
    required this.selected,
    required this.pressed,
    required this.onTap,
    required this.palette,
    required this.iconSize,
    required this.labelStyle,
    required this.showLabel,
    required this.textScaler,
  });

  final HarmonyGlowNavigationItem item;
  final bool selected;
  final bool pressed;
  final VoidCallback onTap;
  final HarmonyGlowPalette palette;
  final double iconSize;
  final TextStyle? labelStyle;
  final bool showLabel;
  final TextScaler textScaler;

  @override
  Widget build(BuildContext context) {
    final color = selected ? palette.activeColor : palette.inactiveColor;
    final baseStyle =
        labelStyle ??
        Theme.of(context).textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w700,
          height: 1.05,
        ) ??
        const TextStyle(fontSize: 12, fontWeight: FontWeight.w700);

    return Semantics(
      button: true,
      selected: selected,
      label: item.tooltip ?? item.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: IconTheme.merge(
          data: IconThemeData(color: color, size: iconSize),
          child: DefaultTextStyle(
            style: baseStyle.copyWith(color: color),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                AnimatedScale(
                  scale: pressed ? .88 : 1,
                  duration: Duration(milliseconds: pressed ? 80 : 360),
                  curve: pressed ? Curves.easeOutCubic : Curves.elasticOut,
                  child: selected ? item.activeIcon ?? item.icon : item.icon,
                ),
                if (showLabel) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    item.label,
                    textScaler: textScaler.clamp(
                      minScaleFactor: 1,
                      maxScaleFactor: 1.2,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HarmonyGlowMaterialPainter extends CustomPainter {
  const _HarmonyGlowMaterialPainter({
    required this.borderRadius,
    required this.palette,
    required this.materialLevel,
    required this.effectTuning,
    required this.glowAlignment,
    required this.animationValue,
  });

  final BorderRadius borderRadius;
  final HarmonyGlowPalette palette;
  final HarmonyGlowMaterialLevel materialLevel;
  final HarmonyGlowEffectTuning effectTuning;
  final Alignment glowAlignment;
  final double animationValue;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect);
    final colors = palette.glowColors.isEmpty
        ? const <Color>[Color(0xFF80D8FF)]
        : palette.glowColors;
    final basePaint = Paint()
      ..color = palette.surfaceTint.withValues(
        alpha: (materialLevel.fillOpacity * effectTuning.surfaceScale).clamp(
          0,
          1,
        ),
      );

    canvas.drawRRect(rrect, basePaint);

    final center = glowAlignment.alongSize(size);
    final largest = math.max(size.width, size.height);
    for (var i = 0; i < colors.length; i++) {
      final phase = (animationValue + i / colors.length) * math.pi * 2;
      final offset = Offset(
        math.cos(phase) * size.width * .09,
        math.sin(phase) * size.height * .12,
      );
      final radius = largest * (.55 + i * .08);
      final glowRect = Rect.fromCircle(center: center + offset, radius: radius);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            colors[i].withValues(
              alpha: (materialLevel.glowOpacity * effectTuning.glowScale * .38)
                  .clamp(0, 1),
            ),
            colors[i].withValues(
              alpha: (materialLevel.glowOpacity * effectTuning.glowScale * .1)
                  .clamp(0, 1),
            ),
            Colors.transparent,
          ],
          stops: const <double>[0, .42, 1],
        ).createShader(glowRect)
        ..blendMode = BlendMode.plus;
      canvas.drawOval(glowRect, paint);
    }

    final sweepX = (animationValue * 2 - .5) * size.width;
    final specularRect = Rect.fromLTWH(
      sweepX,
      -size.height * .35,
      size.width * .68,
      size.height * 1.5,
    );
    canvas.drawOval(
      specularRect,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            Colors.white.withValues(
              alpha:
                  (materialLevel.specularOpacity * effectTuning.specularScale)
                      .clamp(0, 1),
            ),
            Colors.white.withValues(
              alpha:
                  (materialLevel.specularOpacity *
                          effectTuning.specularScale *
                          .55)
                      .clamp(0, 1),
            ),
            Colors.white.withValues(
              alpha:
                  (materialLevel.specularOpacity *
                          effectTuning.specularScale *
                          .2)
                      .clamp(0, 1),
            ),
            Colors.transparent,
          ],
        ).createShader(specularRect)
        ..blendMode = BlendMode.screen,
    );

    final edgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          palette.edgeHighlight.withValues(alpha: .9),
          palette.edgeHighlight.withValues(alpha: .2),
          palette.edgeShadow.withValues(alpha: .26),
        ],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(.6), edgePaint);

    final topLine = Paint()
      ..shader = LinearGradient(
        colors: <Color>[
          Colors.transparent,
          palette.edgeHighlight.withValues(alpha: .7),
          Colors.transparent,
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, 1));
    canvas.drawLine(const Offset(12, 1), Offset(size.width - 12, 1), topLine);
  }

  @override
  bool shouldRepaint(covariant _HarmonyGlowMaterialPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.palette != palette ||
        oldDelegate.materialLevel != materialLevel ||
        oldDelegate.effectTuning != effectTuning ||
        oldDelegate.glowAlignment != glowAlignment ||
        oldDelegate.animationValue != animationValue;
  }
}

class _NavigationGlowPainter extends CustomPainter {
  const _NavigationGlowPainter({
    required this.itemCount,
    required this.visualIndex,
    required this.palette,
    required this.materialLevel,
    required this.effectTuning,
    required this.interactionAlignment,
    required this.targetInteractionAlignment,
    required this.interactionProgress,
    required this.elasticEnergy,
    required this.elasticPull,
    required this.progress,
  });

  final int itemCount;
  final double visualIndex;
  final HarmonyGlowPalette palette;
  final HarmonyGlowMaterialLevel materialLevel;
  final HarmonyGlowEffectTuning effectTuning;
  final Alignment interactionAlignment;
  final Alignment targetInteractionAlignment;
  final double interactionProgress;
  final double elasticEnergy;
  final Offset elasticPull;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (itemCount <= 0) {
      return;
    }

    final itemWidth = size.width / itemCount;
    final colors = palette.glowColors.isEmpty
        ? const <Color>[Color(0xFF80D8FF)]
        : palette.glowColors;

    if (interactionProgress > 0) {
      final pointerCenter = interactionAlignment.alongSize(size);
      final targetCenter = targetInteractionAlignment.alongSize(size);
      final lagVector = targetCenter - pointerCenter;
      for (var i = 0; i < colors.length; i++) {
        final offset = Offset(
          (i - 1) * itemWidth * .22,
          (i.isEven ? -1 : 1) * 8,
        );
        final causticRect = Rect.fromCenter(
          center: pointerCenter + offset,
          width: itemWidth * (1.28 + i * .18),
          height: size.height * .95,
        );
        canvas.drawOval(
          causticRect,
          Paint()
            ..shader = RadialGradient(
              colors: <Color>[
                colors[i].withValues(
                  alpha:
                      (materialLevel.glowOpacity *
                              effectTuning.glowScale *
                              interactionProgress *
                              .72)
                          .clamp(0, 1),
                ),
                colors[i].withValues(
                  alpha:
                      (materialLevel.glowOpacity *
                              effectTuning.glowScale *
                              interactionProgress *
                              .18)
                          .clamp(0, 1),
                ),
                Colors.transparent,
              ],
            ).createShader(causticRect)
            ..blendMode = BlendMode.plus,
        );
      }

      final lensRect = Rect.fromCenter(
        center: pointerCenter,
        width: itemWidth * (1.14 + elasticEnergy * .18),
        height: size.height * (.74 - elasticEnergy * .035),
      );
      canvas.drawOval(
        lensRect,
        Paint()
          ..shader = RadialGradient(
            colors: <Color>[
              Colors.white.withValues(
                alpha: (.3 * effectTuning.specularScale * interactionProgress)
                    .clamp(0, 1),
              ),
              Colors.white.withValues(
                alpha: (.08 * effectTuning.specularScale * interactionProgress)
                    .clamp(0, 1),
              ),
              Colors.transparent,
            ],
          ).createShader(lensRect)
          ..blendMode = BlendMode.screen,
      );

      if (elasticEnergy > 0) {
        final dragDirection = elasticPull.distance == 0
            ? Offset.zero
            : elasticPull / elasticPull.distance;
        final edgeBias = Offset(
          dragDirection.dx * itemWidth * .1,
          dragDirection.dy * size.height * .055,
        );
        final tailRect = Rect.fromCenter(
          center: pointerCenter - lagVector * .32 + edgeBias,
          width:
              (itemWidth *
                      (1.08 +
                          elasticEnergy * .28 +
                          elasticPull.dx.abs().clamp(0.0, 1.0) * .16))
                  .clamp(itemWidth, itemWidth * 1.75),
          height:
              size.height *
              (.46 +
                  elasticEnergy * .08 +
                  elasticPull.dy.abs().clamp(0.0, 1.0) * .12),
        );
        canvas.drawOval(
          tailRect,
          Paint()
            ..shader = RadialGradient(
              colors: <Color>[
                Colors.white.withValues(
                  alpha:
                      (.16 *
                              effectTuning.specularScale *
                              interactionProgress *
                              elasticEnergy)
                          .clamp(0, 1),
                ),
                colors.first.withValues(
                  alpha:
                      (.1 *
                              effectTuning.glowScale *
                              interactionProgress *
                              elasticEnergy)
                          .clamp(0, 1),
                ),
                Colors.transparent,
              ],
            ).createShader(tailRect)
            ..blendMode = BlendMode.screen,
        );
      }
    }

    // Native HDS only exposes the bright press lens while the pointer is down.
    // The selected-index transition should not leave a separate white flash.
  }

  @override
  bool shouldRepaint(covariant _NavigationGlowPainter oldDelegate) {
    return oldDelegate.itemCount != itemCount ||
        oldDelegate.visualIndex != visualIndex ||
        oldDelegate.palette != palette ||
        oldDelegate.materialLevel != materialLevel ||
        oldDelegate.effectTuning != effectTuning ||
        oldDelegate.interactionAlignment != interactionAlignment ||
        oldDelegate.targetInteractionAlignment != targetInteractionAlignment ||
        oldDelegate.interactionProgress != interactionProgress ||
        oldDelegate.elasticEnergy != elasticEnergy ||
        oldDelegate.elasticPull != elasticPull ||
        oldDelegate.progress != progress;
  }
}
