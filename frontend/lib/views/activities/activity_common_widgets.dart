import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../backend/service/activities/activity_models.dart';
import '../../backend/service/activities/activity_transport.dart';

/// 打开官方活动页（默认用系统浏览器；测试注入覆盖）。
Future<bool> openActivityOfficialPage(String aid) async {
  final uri = aid.trim().isEmpty
      ? Uri.parse(activityOfficialPageBase)
      : Uri.parse(activityOfficialUrl(aid));
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

String activityRegistrationLabel(RegistrationState state) {
  switch (state) {
    case RegistrationState.available:
      return '可报名';
    case RegistrationState.full:
      return '已满员';
    case RegistrationState.registered:
      return '已报名';
    case RegistrationState.notOpen:
      return '未开放';
    case RegistrationState.closed:
      return '已截止';
    case RegistrationState.restricted:
      return '资格受限';
    case RegistrationState.waitlisted:
      return '候补中';
    case RegistrationState.unknown:
      return '状态未知';
  }
}

String activityStatusLabel(ActivityStatus status) {
  switch (status) {
    case ActivityStatus.upcoming:
      return '即将开始';
    case ActivityStatus.ongoing:
      return '进行中';
    case ActivityStatus.ended:
      return '已结束';
    case ActivityStatus.unknown:
      return '时间未知';
  }
}

Color activityStateColor(BuildContext context, RegistrationState state) {
  final scheme = Theme.of(context).colorScheme;
  switch (state) {
    case RegistrationState.available:
      return const Color(0xFF10B981);
    case RegistrationState.registered:
      return scheme.primary;
    case RegistrationState.full:
    case RegistrationState.restricted:
      return const Color(0xFFEF4444);
    case RegistrationState.notOpen:
    case RegistrationState.unknown:
      return scheme.onSurfaceVariant;
    case RegistrationState.closed:
      return scheme.outline;
    case RegistrationState.waitlisted:
      return const Color(0xFFF59E0B);
  }
}

String activityRemainderText(SchoolActivity a) {
  if (!a.hasReliableRemainder) {
    if (a.effectiveRegistrationState == RegistrationState.full) return '余位已满';
    return '余位未知';
  }
  return '已报 ${a.registerCount} 人 剩余 ${a.remainder} 个名额';
}

String activityMetaLine(SchoolActivity a) {
  final parts = <String>[
    if (a.category.isNotEmpty) a.category,
    if (a.partakeScore != null) '参与分 ${formatActivityScore(a.partakeScore!)}',
  ];
  return joinActivityMeta(parts);
}

String formatActivityScore(double score) {
  if (score == score.roundToDouble()) return score.toInt().toString();
  return score.toStringAsFixed(1);
}

/// 隐藏“积分未分配”占位状态，其余状态原样返回。
String? visibleActivityScoreStatus(String raw) {
  final s = raw.trim();
  if (s.isEmpty || s == '积分未分配') return null;
  return s;
}

/// 状态标签胶囊。
class ActivityStatusChip extends StatelessWidget {
  const ActivityStatusChip({
    super.key,
    required this.label,
    required this.color,
  });
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// 活动海报：统一 5:7，优先内存缓存，在线时按可见区域懒加载；失败/无图显示圆角灰色占位。
class ActivityPoster extends StatefulWidget {
  const ActivityPoster({
    super.key,
    this.activity,
    this.posterUrl,
    this.borderRadius = 12,
    this.fit = BoxFit.cover,
  }) : assert(
         activity != null || posterUrl != null,
         'activity 或 posterUrl 必须提供其一',
       );

  /// 原学务活动的便捷入口；与 [posterUrl] 二选一。
  final SchoolActivity? activity;

  /// 任意数据源解析后的海报地址。职业平台传入只读活动，不接触学务模型。
  final String? posterUrl;
  final double borderRadius;
  final BoxFit fit;
  String get _url => posterUrl ?? activity?.posterUrl ?? '';

  @override
  State<ActivityPoster> createState() => _ActivityPosterState();
}

class _ActivityPosterState extends State<ActivityPoster> {
  Uint8List? _loadedBytes;
  String? _requestedUrl;
  Object? _revision;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureLoaded();
  }

  @override
  void didUpdateWidget(covariant ActivityPoster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._url != widget._url) {
      _loadedBytes = null;
      _requestedUrl = null;
      _ensureLoaded();
    }
  }

  void _ensureLoaded() {
    final url = widget._url;
    if (url.isEmpty) return;
    final scope = ActivityPosterCacheScope.maybeOf(context);
    if (scope == null) return;
    if (_revision != scope.revision) {
      _revision = scope.revision;
      _requestedUrl = null;
    }
    final cached = scope.lookup(url);
    if (cached != null) {
      _loadedBytes = cached;
      return;
    }
    final fetcher = scope.fetch;
    if (fetcher == null || _requestedUrl == url) return;
    _requestedUrl = url;
    unawaited(
      fetcher(url)
          .then((bytes) {
            if (!mounted || widget._url != url) return;
            if (bytes != null && bytes.isNotEmpty) {
              setState(() => _loadedBytes = bytes);
            }
          })
          .catchError((_) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scope = ActivityPosterCacheScope.maybeOf(context);
    final bytes = widget._url.isEmpty
        ? null
        : (scope?.lookup(widget._url) ?? _loadedBytes);
    final Widget fallback = Image.asset(
      'assets/error.png',
      fit: widget.fit,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, _, _) => const SizedBox.expand(),
    );
    final Widget child;
    if (bytes != null) {
      final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
      child = LayoutBuilder(
        builder: (context, constraints) {
          final cacheW = widget.fit == BoxFit.cover && constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? (constraints.maxWidth * dpr).round()
              : null;
          return Image.memory(
            bytes,
            fit: widget.fit,
            width: double.infinity,
            height: double.infinity,
            cacheWidth: cacheW,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => fallback,
          );
        },
      );
    } else {
      child = fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: ColoredBox(color: scheme.surfaceContainerHighest, child: child),
    );
  }
}

/// 点击海报查看大图弹窗。
Future<void> showActivityPosterLightbox(
  BuildContext context,
  Object poster, {
  required Uint8List? Function(String url) lookup,
  Future<Uint8List?> Function(String url)? fetch,
}) async {
  final String url;
  if (poster is SchoolActivity) {
    url = poster.posterUrl;
  } else if (poster is String) {
    url = poster;
  } else {
    throw ArgumentError.value(poster, 'poster', '仅支持学务活动或海报地址');
  }
  await showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: ActivityPosterCacheScope(
        lookup: lookup,
        fetch: fetch,
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520, maxHeight: 720),
              child: AspectRatio(
                aspectRatio: 5 / 7,
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 3.0,
                  child: ActivityPoster(
                    posterUrl: url,
                    borderRadius: 16,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: IconButton.filledTonal(
                tooltip: '关闭预览',
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 把海报字节缓存查找与在线懒加载函数注入下层 Widget（避免测试触发 Image.network）。
class ActivityPosterCacheScope extends InheritedWidget {
  const ActivityPosterCacheScope({
    super.key,
    required this.lookup,
    this.fetch,
    this.revision,
    required super.child,
  });
  final Object? revision;
  final Uint8List? Function(String url) lookup;
  final Future<Uint8List?> Function(String url)? fetch;
  static ActivityPosterCacheScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ActivityPosterCacheScope>();
  @override
  bool updateShouldNotify(ActivityPosterCacheScope oldWidget) =>
      lookup != oldWidget.lookup ||
      fetch != oldWidget.fetch ||
      revision != oldWidget.revision;
}
