import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../core/service/platform_info.dart';
import '../../settings/settings_banner_background.dart';
import '../actions/oobe_test_actions.dart';
import '../models/oobe_models.dart';

/// 预览动效是否应播放：遵循系统“减少动态效果”设置，并可在不可见时暂停。
bool oobeMotionEnabled(BuildContext context) {
  final media = MediaQuery.maybeOf(context);
  if (media != null && media.disableAnimations) return false;
  return true;
}

/// 共享的动画时间倍率（开启减少动态效果时为 0）。
double oobeMotionScale(BuildContext context) =>
    oobeMotionEnabled(context) ? 1 : 0;

/// 轻量入场：淡入 + 少量上移，无弹跳。
class OobeReveal extends StatelessWidget {
  const OobeReveal({
    super.key,
    required this.child,
    this.delay = Duration.zero,
  });
  final Widget child;
  final Duration delay;

  @override
  Widget build(BuildContext context) {
    if (!oobeMotionEnabled(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, (1 - value) * 10),
          child: child,
        ),
      ),
    );
  }
}

/// 功能动态预览的统一容器：裁剪并居中；未知类型安全回退到占位图标。
class OobePreviewStage extends StatelessWidget {
  const OobePreviewStage({
    super.key,
    required this.spec,
    required this.active,
    this.maxHeight = 360,
  });

  final OobePreviewSpec spec;
  final bool active;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    Widget child = switch (spec.type) {
      OobePreviewType.appIcon => const OobeReveal(child: _AppIconPreview()),
      OobePreviewType.notification => _NotificationPreview(
        data: spec.data,
        active: active,
      ),
      OobePreviewType.timetable => _TimetablePreview(active: active),
      OobePreviewType.timetableWidget => _TimetableWidgetPreview(
        active: active,
      ),
      OobePreviewType.gradeCard => _GradeCardPreview(
        data: spec.data,
        active: active,
      ),
      OobePreviewType.chart => _ChartPreview(data: spec.data, active: active),
      OobePreviewType.lectureCard => _LectureCardPreview(
        data: spec.data,
        active: active,
      ),
      OobePreviewType.appearance => _AppearancePreview(data: spec.data),
      OobePreviewType.icon => _IconPreview(icon: spec.data['icon']?.toString()),
      OobePreviewType.image => _ImagePreview(
        path: spec.data['path']?.toString(),
      ),
      OobePreviewType.settings => _SettingsPreview(data: spec.data),
      OobePreviewType.featureGrid => _FeatureGridPreview(
        features: spec.data['items'],
      ),
      OobePreviewType.none => const SizedBox.shrink(),
    };
    if (spec.type == OobePreviewType.none) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Center(heightFactor: 1.0, child: child),
    );
  }
}

class _AppIconPreview extends StatelessWidget {
  const _AppIconPreview();

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final version = OobeAppMetadata.version;
    // 静态横幅不播放动画；入口动效统一由 OobeReveal 控制。
    oobeMotionEnabled(context);
    return Semantics(
      label: 'Grade Monitor $version',
      image: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: SizedBox(
            width: double.infinity,
            height: compact ? 188 : 216,
            child: Material(
              color: const Color(0xFFC7DAF4),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const Positioned.fill(child: SettingsBannerBackground()),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 20,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SvgPicture.asset(
                            'assets/grade_monitor_logo.svg',
                            width: compact ? 188 : 220,
                            height: compact ? 28 : 34,
                            fit: BoxFit.contain,
                            colorFilter: const ColorFilter.mode(
                              Color(0xFF0E2340),
                              BlendMode.srcIn,
                            ),
                          ),
                          if (version.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              version,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.4,
                                color: Color(0xFF1A365D),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 模拟系统通知卡片。不调用任何通知接口，仅本地绘制。
class _NotificationPreview extends StatelessWidget {
  const _NotificationPreview({required this.data, required this.active});
  final Map<String, dynamic> data;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = (data['title'] ?? '即将开始').toString();
    final body = (data['body'] ?? '').toString();
    final detail = (data['detail'] ?? '').toString();
    final animate = active && oobeMotionEnabled(context);
    final card = Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: scheme.shadow.withValues(alpha: .10),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.notifications_rounded,
              size: 19,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                if (body.isNotEmpty)
                  Text(
                    body,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
    if (!animate) return card;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
      child: card,
      builder: (context, value, child) => Opacity(
        opacity: value.clamp(0, 1),
        child: Transform.translate(
          offset: Offset(0, (1 - value) * 20),
          child: child,
        ),
      ),
    );
  }
}

/// 模拟周课表，不读取真实课表数据。
class _TimetablePreview extends StatefulWidget {
  const _TimetablePreview({required this.active});
  final bool active;
  @override
  State<_TimetablePreview> createState() => _TimetablePreviewState();
}

class _TimetablePreviewState extends State<_TimetablePreview>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    if (widget.active) _controller.forward();
  }

  @override
  void didUpdateWidget(covariant _TimetablePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _controller.forward(from: 0);
    } else if (!widget.active && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  int? _selected;
  bool _moved = false;
  static const _courses = [
    ('周一', '周一', '高数', '1', 3, 2),
    ('周二', '周二', '英语', '2', 4, 1),
    ('周三', '周三', '物理', '3', 2, 2),
    ('周四', '周四', '编程', '4', 5, 1),
    ('周五', '周五', '讲座', '5', 3, 2),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.min(constraints.maxWidth, 420.0);
        return SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '第 2 周',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _moved = !_moved),
                    child: Text(_moved ? '恢复' : '模拟调课'),
                  ),
                  TextButton(
                    onPressed: () => setState(
                      () => _selected = _selected == null ? 2 : null,
                    ),
                    child: Text(_selected == null ? '日视图' : '周视图'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    for (var d = 0; d < 5; d++)
                      if (_selected == null || d == _selected) ...[
                        Expanded(
                          child: Column(
                            children: [
                              Text(
                                _courses[d].$1,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: d == 2
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 8),
                              for (var row = 0; row < 6; row++)
                                Builder(
                                  builder: (context) {
                                    final match = _courses.where(
                                      (c) =>
                                          c.$4 == '${d + 1}' &&
                                          c.$6 + (_moved ? 2 : 0) == row,
                                    );
                                    if (match.isEmpty) {
                                      return Container(
                                        height: 23,
                                        margin: const EdgeInsets.only(
                                          bottom: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: scheme.onSurface.withValues(
                                            alpha: .045,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                      );
                                    }
                                    return AnimatedBuilder(
                                      animation: _controller,
                                      builder: (context, _) {
                                        final v = Curves.easeOutCubic.transform(
                                          _controller.value.clamp(0, 1),
                                        );
                                        return Opacity(
                                          opacity:
                                              widget.active &&
                                                  oobeMotionEnabled(context)
                                              ? v
                                              : 1,
                                          child: GestureDetector(
                                            onTap: () => setState(
                                              () => _selected =
                                                  _selected == null ? d : null,
                                            ),
                                            child: Container(
                                              height: 23,
                                              margin: const EdgeInsets.only(
                                                bottom: 4,
                                              ),
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                color: scheme.primary
                                                    .withValues(
                                                      alpha: d == 2 ? .22 : .12,
                                                    ),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                match.first.$3,
                                                maxLines: 1,
                                                overflow: TextOverflow.clip,
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                  color: scheme.onSurface,
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    );
                                  },
                                ),
                            ],
                          ),
                        ),
                        if (d != 4) const SizedBox(width: 4),
                      ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 4×2 桌面课表模拟：双行日程、右侧时间、统一主题色浅底。
/// 自动演示第一节结束后第二节上移、新课程从下方补入并停留后恢复。
class _TimetableWidgetPreview extends StatefulWidget {
  const _TimetableWidgetPreview({required this.active});
  final bool active;
  @override
  State<_TimetableWidgetPreview> createState() =>
      _TimetableWidgetPreviewState();
}

class _TimetableWidgetPreviewState extends State<_TimetableWidgetPreview>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _timer;
  int _phase = 0;
  bool _active = false;
  bool _motion = false;
  bool _visible = true;

  static const _slots = [
    ('高等数学', '东教楼123  小洁', '08:00', '09:40'),
    ('大学物理', '理学院201  小越', '10:00', '11:40'),
    ('大学英语', '明德楼305', '14:00', '15:40'),
  ];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _active = widget.active;
    _motion = widget.active && !_systemReducedMotion();
    if (_motion) _schedule();
  }

  bool _systemReducedMotion() => WidgetsBinding
      .instance
      .platformDispatcher
      .accessibilityFeatures
      .disableAnimations;

  void _pause() {
    _timer?.cancel();
    _timer = null;
    _controller.stop();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (!_active || !_motion) return;
    _timer = Timer(const Duration(milliseconds: 1500), _advance);
  }

  void _onVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    _active = widget.active && visible;
    _motion = _active && oobeMotionEnabled(context);
    if (!_active || !_motion) {
      _pause();
    } else if (_timer == null && !_controller.isAnimating) {
      _schedule();
    }
  }

  void _advance() {
    if (!mounted || !_active || !_motion) return;
    if (_controller.isAnimating) return;
    _controller.forward(from: 0).whenCompleteOrCancel(() {
      if (!mounted || !_active || !_motion) return;
      setState(() => _phase = (_phase + 1) % _slots.length);
      _controller.value = 0;
      _schedule();
    });
  }

  @override
  void didUpdateWidget(covariant _TimetableWidgetPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    _active = widget.active && _visible && TickerMode.of(context);
    _motion = _active && oobeMotionEnabled(context);
    if (_active && _motion) {
      if (_timer == null && !_controller.isAnimating) _schedule();
    } else {
      _pause();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active =
        _active && widget.active && TickerMode.valuesOf(context).enabled;
    return TickerMode(
      enabled: active,
      child: _VisibilityAlive(
        onChanged: _onVisible,
        child: _buildCard(context),
      ),
    );
  }

  Widget _buildCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = Color.alphaBlend(
      scheme.primary.withValues(alpha: .11),
      scheme.surfaceContainerLow,
    );
    final arrive = _slots[(_phase + 2) % _slots.length];
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.min(constraints.maxWidth, 400.0);
        Widget row(
          int slot,
          String title,
          String place,
          String start,
          String end, {
          double opacity = 1,
        }) {
          return Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: base,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Opacity(
              opacity: opacity,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          place,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        start,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        end,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }

        final first = _slots[_phase % _slots.length];
        final second = _slots[(_phase + 1) % _slots.length];
        final reduced = !oobeMotionEnabled(context) || !widget.active;
        final Widget content = reduced
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  row(0, first.$1, first.$2, first.$3, first.$4),
                  const SizedBox(height: 5),
                  row(1, second.$1, second.$2, second.$3, second.$4),
                ],
              )
            : AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final t = Curves.easeInOutCubic.transform(_controller.value);
                  // 0→1: 第一节移出，第二节上移；结束瞬间新课程出现在底部，再整体保持稳定。
                  final shift = t * 57;
                  final newOpacity = ((_controller.value - .55) / .45)
                      .clamp(0, 1)
                      .toDouble();
                  return ClipRect(
                    child: SizedBox(
                      height: 114,
                      child: Stack(
                        alignment: Alignment.topCenter,
                        children: [
                          Positioned(
                            top: -shift,
                            left: 0,
                            right: 0,
                            child: Opacity(
                              opacity: (1 - t * 1.6).clamp(0, 1).toDouble(),
                              child: row(
                                0,
                                first.$1,
                                first.$2,
                                first.$3,
                                first.$4,
                              ),
                            ),
                          ),
                          Positioned(
                            top: 57 - shift,
                            left: 0,
                            right: 0,
                            child: row(
                              1,
                              second.$1,
                              second.$2,
                              second.$3,
                              second.$4,
                            ),
                          ),
                          Positioned(
                            top: 57 - shift + 57,
                            left: 0,
                            right: 0,
                            child: Opacity(
                              opacity: newOpacity,
                              child: row(
                                2,
                                arrive.$1,
                                arrive.$2,
                                arrive.$3,
                                arrive.$4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
        return Semantics(
          label: '桌面课表预览，双行日程，统一主题色背景',
          child: Container(
            width: width,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                      height: 1.3,
                    ),
                    children: [
                      const TextSpan(text: '9月8日  第2周  '),
                      TextSpan(
                        text: '星期一',
                        style: TextStyle(color: scheme.primary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.35,
                  child: content,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _GradeCardPreview extends StatelessWidget {
  const _GradeCardPreview({required this.data, required this.active});
  final Map<String, dynamic> data;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: AppGlobals.good,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '新增成绩',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              Text(
                '模拟',
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: .7),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            (data['title'] ?? '高等数学').toString(),
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '2026 秋季学期',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              TweenAnimationBuilder<double>(
                duration: const Duration(milliseconds: 620),
                tween: Tween(
                  begin: active && oobeMotionEnabled(context) ? 0.0 : null,
                  end: double.tryParse('${data['score']}') ?? 92,
                ),
                builder: (_, value, child) => Text(
                  value.round().toString(),
                  style: TextStyle(
                    fontSize: 38,
                    fontWeight: FontWeight.w800,
                    height: 1,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '绩点 ${data['gpa'] ?? 4.0}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      '位次上升 ${data['rankDelta'] ?? 3} 名',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 轻量自绘折线图，不引入图表依赖。
class _ChartPreview extends StatelessWidget {
  const _ChartPreview({required this.data, required this.active});
  final Map<String, dynamic> data;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final values = <double>[];
    final raw = data['values'];
    if (raw is List) {
      for (final v in raw) {
        if (v is num) values.add(v.toDouble());
      }
    }
    final chartValues = values.length >= 2
        ? values
        : const [3.42, 3.55, 3.61, 3.78, 3.84, 3.91];
    final title = (data['title'] ?? '绩点变化').toString();
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const Spacer(),
              Text(
                '模拟数据',
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: .7),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 128,
            width: 320,
            child: TweenAnimationBuilder<double>(
              duration: const Duration(milliseconds: 680),
              tween: Tween(
                begin: active && oobeMotionEnabled(context) ? 0.0 : 1.0,
                end: 1.0,
              ),
              builder: (_, progress, child) => CustomPaint(
                painter: _ChartPainter(
                  values: chartValues,
                  color: scheme.primary,
                  grid: scheme.onSurface.withValues(alpha: .10),
                  progress: progress,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.values,
    required this.color,
    required this.grid,
    required this.progress,
  }) : super();
  final List<double> values;
  final Color color;
  final Color grid;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final min = values.reduce(math.min);
    final max = values.reduce(math.max);
    final span = max - min == 0 ? 1.0 : max - min;
    final count = values.length;
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i < 4; i++) {
      final y = size.height * (i / 3);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(-4, -4, (size.width + 8) * progress, size.height + 8),
    );
    final path = Path();
    final fill = Path();
    final points = <Offset>[];
    for (var i = 0; i < count; i++) {
      final x = size.width * (i / (count - 1));
      final normalized = ((values[i] - min) / span).clamp(0.0, 1.0);
      final y = size.height - 10 - normalized * (size.height - 20);
      points.add(Offset(x, y));
      if (i == 0) {
        path.moveTo(x, y);
        fill.moveTo(x, size.height);
        fill.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fill.lineTo(x, y);
      }
    }
    fill.lineTo(size.width, size.height);
    fill.close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: .10));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    final dotPaint = Paint()..color = color;
    for (final p in points) {
      canvas.drawCircle(p, 3.2, dotPaint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ChartPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.values != values ||
      oldDelegate.color != color;
}

class _LectureCardPreview extends StatelessWidget {
  const _LectureCardPreview({required this.data, required this.active});
  final Map<String, dynamic> data;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = (data['title'] ?? '中国社会科学研究方法').toString();
    final time = (data['time'] ?? '14:30').toString();
    final location = (data['location'] ?? '图书馆报告厅').toString();
    final capacity = math.max(1, int.tryParse('${data['capacity']}') ?? 120);
    final remaining = (int.tryParse('${data['remaining']}') ?? 18).clamp(
      0,
      capacity,
    );
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 820),
      tween: Tween(
        begin: active && oobeMotionEnabled(context)
            ? math.min(capacity, remaining + 5).toDouble()
            : remaining.toDouble(),
        end: remaining.toDouble(),
      ),
      builder: (_, seats, child) {
        return Container(
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '讲座',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '虚构活动',
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant.withValues(alpha: .7),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                title,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    time,
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Icon(
                    Icons.place_outlined,
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      location,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Text(
                    '报名中',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '余 ${seats.round()} 位',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: 1 - seats / capacity,
                  minHeight: 5,
                  backgroundColor: scheme.onSurface.withValues(alpha: .08),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 主题预览：仅渲染一张受控色彩的小卡片；实际切换由控件的局部覆盖实现。
class _AppearancePreview extends StatelessWidget {
  const _AppearancePreview({required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 260,
      height: 168,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Center(child: _SettingsPreview(compact: true)),
    );
  }
}

class _SettingsPreview extends StatelessWidget {
  const _SettingsPreview({this.compact = false, this.data});
  final bool compact;
  final Map<String, dynamic>? data;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: compact ? 190 : 300,
      padding: EdgeInsets.all(compact ? 12 : 18),
      decoration: BoxDecoration(
        color: compact ? scheme.surface : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(compact ? 16 : 22),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < (compact ? 2 : 4); i++) ...[
            Row(
              children: [
                Container(
                  width: compact ? 22 : 28,
                  height: compact ? 22 : 28,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(
                      alpha: i == 0 ? 1 : .55,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: i == 0
                      ? Icon(
                          Icons.check_rounded,
                          size: compact ? 14 : 16,
                          color: scheme.onPrimaryContainer,
                        )
                      : null,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    height: compact ? 5 : 7,
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: .25),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              ],
            ),
            if (i != (compact ? 1 : 3)) const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}

class _IconPreview extends StatelessWidget {
  const _IconPreview({this.icon});
  final String? icon;

  static IconData lookup(String? name) => switch (name) {
    'notifications' => Icons.notifications_rounded,
    'palette' => Icons.palette_rounded,
    'calendar' => Icons.calendar_month_rounded,
    'grade' => Icons.school_rounded,
    'chart' => Icons.show_chart_rounded,
    'lecture' => Icons.groups_rounded,
    _ => Icons.auto_awesome_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 84,
      height: 84,
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: .65),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Icon(lookup(icon), size: 38, color: scheme.onPrimaryContainer),
    );
  }
}

class _ImagePreview extends StatelessWidget {
  const _ImagePreview({this.path});
  final String? path;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = path;
    if (p == null || p.isEmpty || !p.startsWith('assets/')) {
      return const _IconPreview(icon: 'image');
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Image.asset(
        p,
        fit: BoxFit.contain,
        errorBuilder: (context, error, stack) => Container(
          width: 84,
          height: 84,
          color: scheme.primaryContainer.withValues(alpha: .5),
          child: Icon(
            Icons.broken_image_outlined,
            color: scheme.onPrimaryContainer,
          ),
        ),
      ),
    );
  }
}

class _FeatureGridPreview extends StatelessWidget {
  const _FeatureGridPreview({this.features});
  final Object? features;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <OobeSummaryItem>[];
    if (features is List) {
      for (final item in features as List) {
        final parsed = OobeSummaryItem.tryParse(item);
        if (parsed != null) items.add(parsed);
      }
    }
    final list = items.isNotEmpty
        ? items
        : const [
            OobeSummaryItem(icon: 'grade', title: '成绩监控', subtitle: '查分与排名'),
            OobeSummaryItem(icon: 'calendar', title: '智能课表', subtitle: '调课与日程'),
            OobeSummaryItem(icon: 'lecture', title: '讲座活动', subtitle: '报名与提醒'),
            OobeSummaryItem(icon: 'chart', title: '学业规划', subtitle: '进度与预测'),
            OobeSummaryItem(icon: 'calendar', title: '桌面课表', subtitle: '抬眼即见'),
            OobeSummaryItem(
              icon: 'notifications',
              title: '日程提醒',
              subtitle: '提前通知',
            ),
          ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth > 420;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final item in list)
              Container(
                width: wide ? 170 : 132,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer.withValues(alpha: .7),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        _IconPreview.lookup(item.icon),
                        size: 17,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                          if (item.subtitle.isNotEmpty)
                            Text(
                              item.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 预览用的小型固定色板，避免业务页依赖。
class AppGlobals {
  static const Color good = Color(0xFF2E7D32);
}

/// 只有当组件真正可见时通知预览恢复计时，避免后台或隐藏页留存计时器。
class _VisibilityAlive extends StatefulWidget {
  const _VisibilityAlive({required this.child, required this.onChanged});
  final Widget child;
  final ValueChanged<bool> onChanged;
  @override
  State<_VisibilityAlive> createState() => _VisibilityAliveState();
}

class _VisibilityAliveState extends State<_VisibilityAlive> {
  bool _reported = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onChanged(TickerMode.of(context));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_reported) {
      _reported = true;
      return;
    }
    final visible = TickerMode.of(context);
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onChanged(visible);
      });
    } else {
      widget.onChanged(visible);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
