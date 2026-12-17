/// 签到扫码页面：桌面弹窗 480×440 与移动端全屏取景框。
///
/// 仅做二维码识别与进入官方流程的确认；不展示“签到成功”，不做原生写请求。
library;

import 'dart:async';
import '../../widgets/toast_host.dart';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../backend/service/checkin/checkin_code_parser.dart';
import '../../backend/service/checkin/checkin_verifier.dart';
import '../../backend/service/qrcode/qr_decoder.dart';
import '../../backend/service/qrcode/qr_image_picker.dart';
import '../../core/service/feature_gate_service.dart';
import '../../providers/checkin_provider.dart';

/// 默认官方链接打开回调：仅允许已解析的官方 HTTPS 地址。
Future<bool> defaultOpenOfficialUri(Uri uri) async {
  if (uri.scheme != 'https' || uri.host != CheckinOfficial.host) return false;
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// 扫码页可注入选项（测试用假实现，不触网）。
class QrScanOptions {
  const QrScanOptions({
    this.picker,
    this.decoder,
    this.verifier,
    this.openOfficial,
    this.now,
    this.contextProvider,
  });

  final QrImagePicker? picker;
  final QrDecoder? decoder;
  final CheckinVerifier? verifier;
  final Future<bool> Function(Uri uri)? openOfficial;
  final DateTime Function()? now;
  final Future<CheckinContext> Function(String aid)? contextProvider;
}

/// 弹窗入口。桌面居中卡片约 480×440；移动端全屏。
Future<CheckinVerification?> showQrScanDialog(
  BuildContext context, {
  QrScanOptions options = const QrScanOptions(),
  ValueChanged<CheckinVerification>? onVerification,
  ValueChanged<QrDecodeResult>? onDecode,
  CheckinGateway? gateway,
}) {
  final isDesktop = _isDesktopPlatform();
  if (isDesktop) {
    return showDialog<CheckinVerification>(
      context: context,
      barrierDismissible: true,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.all(20),
        child: QrScanPage(
          options: options,
          onVerification: onVerification,
          onDecode: onDecode,
          gateway: gateway,
        ),
      ),
    );
  }
  return Navigator.of(context).push<CheckinVerification>(
    MaterialPageRoute<CheckinVerification>(
      fullscreenDialog: true,
      builder: (_) => QrScanPage(
        options: options,
        onVerification: onVerification,
        onDecode: onDecode,
        gateway: gateway,
      ),
    ),
  );
}

bool _isDesktopPlatform() {
  if (kIsWeb) return false;
  return defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;
}

/// 入口菜单：相册 / 拍照（移动）。直接返回解码结果，不经扫码会话。
Future<QrDecodeResult?> pickQrImageFromGallery(
  BuildContext context, {
  QrScanOptions options = const QrScanOptions(),
}) async {
  final picker = options.picker ?? QrPlatformInput();
  final decoder = options.decoder ?? QrDecoder.standard;
  try {
    final picked = await picker.pickFromGallery();
    if (picked == null) return null;
    final result = await decoder.decodeBytesAsync(picked.bytes);
    if (context.mounted) {
      final msg = result.hasHits
          ? '已识别二维码'
          : (result.error == QrDecodeError.unsupportedFormat
              ? '不支持该图片格式'
              : '未识别到二维码');
      ToastHost().show(msg);
    }
    return result;
  } on QrInputException catch (e) {
    if (context.mounted) {
      ToastHost().show(e.userMessage);
    }
    return null;
  } catch (_) {
    if (context.mounted) {
      ToastHost().show('无法读取图片，请重试');
    }
    return null;
  }
}

/// 扫码页主体。可独立全屏使用，也可放在 480×440 的桌面 Dialog 中。
class QrScanPage extends StatefulWidget {
  const QrScanPage({
    super.key,
    this.options = const QrScanOptions(),
    this.onVerification,
    this.onDecode,
    this.gateway,
  });

  final QrScanOptions options;
  final ValueChanged<CheckinVerification>? onVerification;
  final ValueChanged<QrDecodeResult>? onDecode;
  final CheckinGateway? gateway;

  static Future<CheckinVerification?> show(
    BuildContext context, {
    QrScanOptions options = const QrScanOptions(),
    ValueChanged<CheckinVerification>? onVerification,
    ValueChanged<QrDecodeResult>? onDecode,
    CheckinGateway? gateway,
  }) {
    return showQrScanDialog(
      context,
      options: options,
      onVerification: onVerification,
      onDecode: onDecode,
      gateway: gateway,
    );
  }

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> with WidgetsBindingObserver {
  late final QrScanController _controller;
  bool _torchOn = false;
  bool _torchAvailable = true;
  bool _processingPick = false;
  bool _cameraStarting = false;
  bool _cameraPermissionDenied = false;
  bool _framePolling = false;
  Timer? _frameTimer;
  String? _cameraError;
  QrCameraPreview? _cameraPreview;
  CheckinVerification? _result;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = QrScanController(
      picker: widget.options.picker,
      decoder: widget.options.decoder,
      verifier: widget.options.verifier ?? CheckinVerifier(gateway: widget.gateway),
      now: widget.options.now,
      contextProvider: widget.options.contextProvider,
    );
    _controller.addListener(_onControllerChanged);
    _controller.onDecode = widget.onDecode;
    _controller.onVerification = widget.onVerification;
    _controller.onCameraStateChanged = _nativeCameraState;
    _registerDrop();
    if (!_isDesktopPlatform() &&
        FeatureGateService.instance.isEnabled(FeatureGateService.flag1113LiveCameraScan)) {
      unawaited(_startCamera());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isDesktopPlatform() ||
        !FeatureGateService.instance.isEnabled(FeatureGateService.flag1113LiveCameraScan)) {
      return;
    }
    if (state == AppLifecycleState.paused) {
      if (_cameraPreview != null) {
        unawaited(_stopCamera());
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_cameraPreview == null &&
          !_cameraStarting &&
          !_cameraPermissionDenied &&
          _controller.outcome == null &&
          _controller.phase != QrScanPhase.multiple) {
        unawaited(_startCamera());
      }
    }
  }

  Future<void> _nativeCameraState(bool on) async {
    if (!on) {
      await _controller.picker.setTorch(false);
    }
  }

  void _registerDrop() {
    QrDropHandler().setListener((Uint8List bytes) {
      if (!mounted || _controller.paused) return;
      unawaited(_controller.decodeBytes(bytes, source: QrImageSource.clipboard));
    });
    // 原生拖放（macOS QrInputBridge）经同一通道回调 onFileDropped。
    QrPlatformDropListener.listen((Uint8List bytes) {
      if (!mounted || _controller.paused) return;
      unawaited(_controller.decodeBytes(bytes, source: QrImageSource.clipboard));
    });
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final o = _controller.outcome;
    if (o != null && _result != o.verification) {
      _result = o.verification;
    }
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stopCamera(notifyUi: false));
    _controller.removeListener(_onControllerChanged);
    _controller.onDecode = null;
    _controller.onVerification = null;
    _controller.dispose();
    QrDropHandler().setListener(null);
    QrPlatformDropListener.stop();
    super.dispose();
  }

  QrLiveCameraInput? get _liveCamera {
    final p = _controller.picker;
    return p is QrLiveCameraInput ? p as QrLiveCameraInput : null;
  }

  Future<void> _startCamera() async {
    if (_cameraStarting || _isDesktopPlatform()) return;
    final liveCamera = _liveCamera;
    if (liveCamera == null) return;
    if (mounted) {
      setState(() {
        _cameraStarting = true;
        _cameraError = null;
        _cameraPermissionDenied = false;
      });
    }
    try {
      final preview = await liveCamera.startCameraPreview();
      if (!mounted) {
        if (preview != null) unawaited(liveCamera.stopCameraPreview());
        return;
      }
      setState(() {
        _cameraStarting = false;
        _cameraPreview = preview;
        if (preview != null) {
          _torchAvailable = preview.torchAvailable;
          _torchOn = false;
        }
      });
      if (preview != null) {
        _ensureFrameLoop();
      }
    } on QrInputException catch (e) {
      if (!mounted) return;
      final ignored = e.code == QrInputErrorCode.missingPlugin || e.code == QrInputErrorCode.unsupported;
      setState(() {
        _cameraStarting = false;
        _cameraPreview = null;
        _cameraPermissionDenied = e.code == QrInputErrorCode.permissionDenied;
        _cameraError = ignored ? null : e.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cameraStarting = false;
        _cameraPreview = null;
        _cameraError = '无法启动相机预览';
      });
    }
  }

  Future<void> _stopCamera({bool notifyUi = true}) async {
    _frameTimer?.cancel();
    _frameTimer = null;
    final hadPreview = _cameraPreview != null;
    _cameraPreview = null;
    _torchOn = false;
    if (notifyUi && mounted && hadPreview) {
      setState(() {});
    }
    final liveCamera = _liveCamera;
    if (liveCamera != null) {
      try {
        await liveCamera.stopCameraPreview();
      } catch (_) {
      }
    }
  }

  void _ensureFrameLoop() {
    if (_framePolling || !mounted || _cameraPreview == null) return;
    unawaited(_pollFrameOnce());
  }

  void _scheduleNextFrame(Duration delay) {
    _frameTimer?.cancel();
    if (!mounted || _cameraPreview == null) return;
    _frameTimer = Timer(delay, () {
      _frameTimer = null;
      _ensureFrameLoop();
    });
  }

  Future<void> _pollFrameOnce() async {
    if (_framePolling || !mounted || _cameraPreview == null) return;
    _framePolling = true;
    var nextDelay = const Duration(milliseconds: 120);
    try {
      if (_controller.paused ||
          _controller.outcome != null ||
          _controller.phase == QrScanPhase.multiple) {
        nextDelay = const Duration(milliseconds: 180);
        return;
      }
      final liveCamera = _liveCamera;
      if (liveCamera == null) return;
      QrCameraFrame? frame;
      try {
        frame = await liveCamera.acquireCameraFrame();
      } catch (_) {
        frame = null;
      }
      if (!mounted || _cameraPreview == null) return;
      if (frame != null && !_controller.paused) {
        QrDecodeResult result;
        try {
          result = await _controller.decoder.decodeGrayAsync(
            frame.grayBytes,
            frame.width,
            frame.height,
          );
        } catch (_) {
          result = const QrDecodeResult(error: QrDecodeError.decodeFailed);
        }
        if (!mounted || _cameraPreview == null) return;
        await _controller.handleLiveCameraDecodeResult(result);
        if (_controller.paused && _torchOn) {
          await _turnOffTorchSilently();
        }
      }
    } finally {
      _framePolling = false;
      _scheduleNextFrame(nextDelay);
    }
  }

  Future<void> _turnOffTorchSilently() async {
    try {
      await _controller.picker.setTorch(false);
    } catch (_) {
    }
    if (mounted) {
      setState(() => _torchOn = false);
    }
  }

  Future<void> _pick(QrImageSource source) async {
    if (_processingPick) return;
    _processingPick = true;
    try {
      await _controller.acquire(source);
    } finally {
      _processingPick = false;
    }
  }

  Future<void> _toggleTorch() async {
    final next = !_torchOn;
    bool ok;
    try {
      ok = await _controller.picker.setTorch(next);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _torchOn = ok ? next : false;
      if (!ok) _torchAvailable = false;
    });
  }

  Future<void> _confirmAndOpen() async {
    final o = _controller.outcome;
    if (o == null) return;
    final v = o.verification;
    final uri = v.officialUri;
    if (!v.canOpenOfficialFlow || uri == null) return;
    if (uri.scheme != 'https' || uri.host != CheckinOfficial.host) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('进入官方签到'),
        content: Text('将打开学校官方页面确认活动 ${v.aid ?? ''} 的签到流程。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('前往官方页面')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final launcher = widget.options.openOfficial ?? defaultOpenOfficialUri;
    var ok = false;
    try {
      ok = await launcher(uri);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok) {
      _controller.markOpenedOfficialFlow();
    } else {
      ToastHost().show('无法打开官方页面，请稍后重试');
    }
  }

  void _retry() {
    _result = null;
    _controller.resetResult();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDesktop = _isDesktopPlatform();
    final content = _buildContent(context, scheme, isDesktop);
    if (isDesktop) {
      return SizedBox(
        width: 480,
        height: 440,
        child: Material(
          color: scheme.surfaceContainerHigh,
          elevation: 6,
          shadowColor: Colors.black26,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: Focus(
            autofocus: true,
            child: _buildShortcuts(content),
          ),
        ),
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.black,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: _buildShortcuts(content),
        ),
      ),
    );
  }

  Widget _buildShortcuts(Widget child) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true): () {
          unawaited(_pick(QrImageSource.clipboard));
        },
        const SingleActivator(LogicalKeyboardKey.keyV, control: true): () {
          unawaited(_pick(QrImageSource.clipboard));
        },
      },
      child: child,
    );
  }

  Widget _buildContent(BuildContext context, ColorScheme scheme, bool isDesktop) {
    final isMobile = !isDesktop;
    final textColor = isMobile ? Colors.white : scheme.onSurface;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 8, 6),
          child: Row(
            children: [
              if (isMobile)
                IconButton(
                  tooltip: '返回',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.white24,
                    shape: const CircleBorder(),
                  ),
                  icon: Icon(Icons.arrow_back_rounded, color: textColor),
                  onPressed: () => Navigator.of(context).maybePop(_result),
                ),
              Expanded(
                child: Text(
                  '扫码签到',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(color: textColor, fontWeight: FontWeight.w600),
                ),
              ),
              if (isDesktop)
                IconButton(
                  tooltip: '关闭',
                  icon: Icon(Icons.close_rounded, color: textColor),
                  onPressed: () => Navigator.of(context).maybePop(_result),
                ) else if (_result != null)
                IconButton(
                  tooltip: '继续扫描',
                  icon: Icon(Icons.refresh_rounded, color: textColor),
                  onPressed: _retry,
                ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: _controller.outcome != null
                ? _buildResult(context, scheme, _controller.outcome!, isMobile)
                : _controller.phase == QrScanPhase.multiple && _controller.hits.length > 1
                    ? _buildMultiChoice(context, scheme, isMobile)
                    : _buildViewfinder(context, scheme, isDesktop),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
          child: MediaQuery.sizeOf(context).width < 480
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _galleryButton(context, scheme, isMobile),
                    const SizedBox(height: 8),
                    _pasteAndCameraRow(context, scheme, isMobile, isDesktop),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: _galleryButton(context, scheme, isMobile)),
                    const SizedBox(width: 10),
                    _pasteAndCameraRow(context, scheme, isMobile, isDesktop),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _galleryButton(BuildContext context, ColorScheme scheme, bool isMobile) {
    return FilledButton.icon(
      key: const ValueKey<String>('qr-gallery-button'),
      onPressed: () => _pick(QrImageSource.gallery),
      icon: const Icon(Icons.photo_library_rounded, size: 18),
      label: const Text('选择图片'),
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
    );
  }

  Widget _pasteAndCameraRow(BuildContext context, ColorScheme scheme, bool isMobile, bool isDesktop) {
    final paste = OutlinedButton.icon(
      key: const ValueKey<String>('qr-paste-button'),
      onPressed: () => _pick(QrImageSource.clipboard),
      icon: const Icon(Icons.content_paste_rounded, size: 18),
      label: const Text('粘贴图片'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        foregroundColor: isMobile ? Colors.white : null,
        side: isMobile ? const BorderSide(color: Colors.white54) : null,
      ),
    );
    if (isDesktop) return paste;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (FeatureGateService.instance.isEnabled(FeatureGateService.flag1113LiveCameraScan))
          IconButton(
            key: const ValueKey<String>('qr-torch-button'),
            tooltip: '闪光灯',
            onPressed: _torchAvailable ? _toggleTorch : null,
            icon: Icon(_torchOn ? Icons.flashlight_on_rounded : Icons.flashlight_off_rounded, color: Colors.white),
          ),
      ],
    );
  }

  Widget _buildViewfinder(BuildContext context, ColorScheme scheme, bool isDesktop) {
    final isMobile = !isDesktop;
    final borderColor = isMobile ? Colors.white70 : scheme.outlineVariant;
    final hintColor = isMobile ? Colors.white70 : scheme.onSurfaceVariant;
    final busy = _controller.phase == QrScanPhase.acquiring || _controller.phase == QrScanPhase.decoding;
    final error = _controller.errorMessage;
    final preview = isMobile ? _cameraPreview : null;
    final displayError = error ?? (isMobile ? _cameraError : null);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: isMobile ? Colors.black : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (preview != null)
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(15),
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: RotatedBox(
                    quarterTurns: preview.quarterTurns,
                    child: SizedBox(
                      width: preview.width.toDouble(),
                      height: preview.height.toDouble(),
                      child: Texture(textureId: preview.textureId),
                    ),
                  ),
                ),
              ),
            ),
          if (!isMobile)
            CustomPaint(
              painter: _FinderFramePainter(color: scheme.primary.withValues(alpha: 0.55)),
              child: const SizedBox(width: 132, height: 132),
            )
          else
            Container(
              width: 208,
              height: 208,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white.withValues(alpha: 0.85), width: 2),
              ),
            ),
          Positioned(
            bottom: isMobile ? 24 : 14,
            left: 16,
            right: 16,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy || (isMobile && _cameraStarting))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: hintColor),
                    ),
                  ),
                Container(
                  padding: preview != null
                      ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
                      : EdgeInsets.zero,
                  decoration: preview != null
                      ? BoxDecoration(
                          color: Colors.black45,
                          borderRadius: BorderRadius.circular(999),
                        )
                      : null,
                  child: Text(
                    busy
                        ? '正在识别'
                        : (isMobile ? '将活动签到码放入框内' : '拖入图片，或选择图片、粘贴图片'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: preview != null ? Colors.white : hintColor, fontSize: 13),
                  ),
                ),
                if (displayError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      displayError,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: isMobile ? Colors.white : scheme.error,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                if (isMobile && _cameraPermissionDenied && !_cameraStarting)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: OutlinedButton.icon(
                      key: const ValueKey<String>('qr-retry-camera-button'),
                      onPressed: _startCamera,
                      icon: const Icon(Icons.photo_camera_rounded, size: 16, color: Colors.white),
                      label: const Text('授权相机', style: TextStyle(color: Colors.white)),
                      style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white54)),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMultiChoice(BuildContext context, ColorScheme scheme, bool isMobile) {
    final textColor = isMobile ? Colors.white : scheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('识别到多个二维码，请选择', style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600)),
        ),
        Expanded(
          child: ListView.separated(
            itemCount: _controller.hits.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final hit = _controller.hits[index];
              final parsed = CheckinCodeParser.parse(hit.payload);
              return ListTile(
                key: ValueKey<String>('qr-hit-$index'),
                tileColor: isMobile ? Colors.white10 : scheme.surfaceContainerHighest,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                leading: Icon(Icons.qr_code_rounded, color: textColor),
                title: Text(
                  parsed.isRecognized ? (parsed.isOfficial ? '官方活动 ${parsed.aid}' : '活动编号 ${parsed.aid}') : '未识别的二维码',
                  style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w500),
                ),
                subtitle: Text(
                  _previewPayload(hit.payload),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: textColor.withValues(alpha: 0.7), fontSize: 12),
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: textColor),
                onTap: () => _controller.selectHit(index),
              );
            },
          ),
        ),
      ],
    );
  }

  String _previewPayload(String payload) {
    // 不猜测未知内容；只显示安全的摘要文本。
    final parsed = CheckinCodeParser.parse(payload);
    if (parsed.isRecognized) return payload.length > 96 ? payload.substring(0, 96) + '…' : payload;
    return '内容未通过官方签到码校验';
  }

  Widget _buildResult(BuildContext context, ColorScheme scheme, QrScanOutcome outcome, bool isMobile) {
    final v = outcome.verification;
    final textColor = isMobile ? Colors.white : scheme.onSurface;
    final subColor = textColor.withValues(alpha: 0.72);
    final recognized = v.recognized;
    final statusColor = v.isSuccess ? Colors.green.shade600 : (recognized ? (isMobile ? Colors.white : scheme.primary) : scheme.error);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                recognized ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: statusColor,
                size: 22,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  recognized ? (v.isSuccess ? '官方已确认' : CheckinVerifier.recognizedMessage) : '未识别',
                  style: TextStyle(color: textColor, fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isMobile ? Colors.white10 : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _kv(textColor, subColor, '来源', recognized ? (v.officialUri?.host ?? '学校官方') : '未知来源'),
                if (v.aid != null) ...<Widget>[
                  const SizedBox(height: 6),
                  _kv(textColor, subColor, '活动编号', v.aid!),
                ],
                const SizedBox(height: 6),
                _kv(textColor, subColor, '状态', v.message),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (recognized)
            Text(
              '是否进入官方签到流程？',
              style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w500),
            )
          else
            Text(
              '该内容不是学校官方活动签到码。',
              style: TextStyle(color: subColor, fontSize: 13),
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (recognized && v.canOpenOfficialFlow && v.officialUri != null)
                FilledButton.icon(
                  key: const ValueKey<String>('qr-open-official-button'),
                  onPressed: _confirmAndOpen,
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('进入官方签到'),
                ),
              TextButton.icon(
                key: const ValueKey<String>('qr-rescan-button'),
                onPressed: _retry,
                icon: Icon(Icons.refresh_rounded, size: 18, color: isMobile ? Colors.white : null),
                label: Text('重新扫描', style: TextStyle(color: isMobile ? Colors.white : null)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kv(Color textColor, Color subColor, String k, String v) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 68, child: Text(k, style: TextStyle(color: subColor, fontSize: 13))),
        Expanded(child: Text(v, style: TextStyle(color: textColor, fontSize: 13, fontWeight: FontWeight.w500))),
      ],
    );
  }
}

class _FinderFramePainter extends CustomPainter {
  const _FinderFramePainter({required this.color});
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 3..strokeCap = StrokeCap.round;
    final r = 18.0;
    final w = size.width;
    final h = size.height;
    const len = 22.0;
    // 四个圆角取景框角标。
    final corners = <Offset>[Offset.zero, Offset(w, 0), Offset(w, h), Offset(0, h)];
    for (var i = 0; i < 4; i++) {
      final c = corners[i];
      final dx = c.dx == 0 ? 1.0 : -1.0;
      final dy = c.dy == 0 ? 1.0 : -1.0;
      final path = Path()
        ..moveTo(c.dx + dx * len, c.dy)
        ..lineTo(c.dx + dx * r, c.dy)
        ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy + dy * r)
        ..lineTo(c.dx, c.dy + dy * len);
      canvas.drawPath(path, p);
    }
  }
  @override
  bool shouldRepaint(covariant _FinderFramePainter oldDelegate) => oldDelegate.color != color;
}
