import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import '../core/service/android_platform_service.dart';

/// 全局 Toast 专用导航器 Key（main.dart 中注册到 MaterialApp）
final toastNavigatorKey = GlobalKey<NavigatorState>();

/// Android 使用系统 Toast，其余平台在安全区顶部展示自绘提示。
class ToastHost {
  static final ToastHost instance = ToastHost._();
  factory ToastHost() => instance;
  ToastHost._();

  OverlayEntry? _entry;

  void show(String message) {
    final text = message.trim();
    if (text.isEmpty) return;

    // Android 手机端统一接入系统原生 Toast，不再自绘浮层
    if (Platform.isAndroid) {
      unawaited(
        AndroidPlatformService.instance.showToast(text, long: text.length > 24),
      );
      return;
    }

    final overlay = toastNavigatorKey.currentState?.overlay;
    if (overlay == null) return;

    // 新弹窗直接顶掉旧弹窗，同屏只保留一个
    _removeEntry();

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _ToastCard(
        message: text,
        onFinished: () {
          if (identical(_entry, entry)) _removeEntry();
        },
      ),
    );
    _entry = entry;
    overlay.insert(entry);
  }

  void _removeEntry() {
    final entry = _entry;
    if (entry == null) return;
    _entry = null;
    // OverlayEntry.mounted remains false until the first frame.
    entry.remove();
    entry.dispose();
  }
}

/// 单条 Toast 卡片：自管淡入淡出动画与 2 秒自动关闭计时
class _ToastCard extends StatefulWidget {
  final String message;
  final VoidCallback onFinished;

  const _ToastCard({required this.message, required this.onFinished});

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _ctrl.forward();
    _timer = Timer(
      Duration(seconds: widget.message.length > 24 ? 4 : 2),
      _fadeOut,
    );
  }

  void _fadeOut() {
    if (!mounted) return;
    _ctrl.reverse().then<void>((_) {
      if (mounted) widget.onFinished();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return IgnorePointer(
      child: SafeArea(
        minimum: const EdgeInsets.symmetric(horizontal: 16),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 32),
            child: FadeTransition(
              opacity: _ctrl,
              child: Semantics(
                liveRegion: true,
                child: Material(
                  color: const Color(0xFFE0E0E0),
                  elevation: 6,
                  shadowColor: Colors.black.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 480),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 11,
                    ),
                    child: Text(
                      widget.message,
                      textAlign: TextAlign.center,
                      softWrap: true,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        height: 1.4,
                        color: Colors.black,
                        decoration: TextDecoration.none,
                      ),
                    ),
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
