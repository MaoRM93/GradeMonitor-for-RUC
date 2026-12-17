import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;

import '../backend/service/checkin/checkin_code_parser.dart';
import '../backend/service/checkin/checkin_verifier.dart';
import '../backend/service/qrcode/qr_decoder.dart';
import '../backend/service/qrcode/qr_image_picker.dart';

/// 扫码会话阶段。
enum QrScanPhase {
  /// 尚未开始，等待选图或相机取景。
  idle,

  /// 正在打开图片源（相册/相机/剪贴板）。
  acquiring,

  /// 正在解码图片。
  decoding,

  /// 已识别到唯一结果，暂停扫描等待用户确认。
  ready,

  /// 识别到多个二维码，等待用户选择。
  multiple,

  /// 已确认校验结果（识别 / 打开官方流程）。
  verified,

  /// 失败或被拒绝。
  failed,
}

/// 已识别二维码的校验视图。
class QrScanOutcome {
  const QrScanOutcome({
    required this.payload,
    required this.parsed,
    required this.verification,
    this.hit,
  });

  final String payload;
  final CheckinCodeParseResult parsed;
  final CheckinVerification verification;
  final QrCodeHit? hit;
}

/// 扫码页状态机（ChangeNotifier，不依赖 Riverpod 容器，便于测试直接注入）。
///
/// 职责：
/// - 识别后暂停扫描，避免重复触发；同一 payload 去重。
/// - 相册选图、相机拍照、剪贴板图片共用同一解码结果处理。
/// - 多码时保留候选列表，由用户选择。
/// - 离开页面或释放时清空会话并通知外部停止相机。
class QrScanController extends ChangeNotifier {
  QrScanController({
    QrImagePicker? picker,
    QrDecoder? decoder,
    CheckinVerifier? verifier,
    DateTime Function()? now,
    Future<CheckinContext> Function(String aid)? contextProvider,
  })  : picker = picker ?? QrPlatformInput(),
        decoder = decoder ?? QrDecoder.standard,
        verifier = verifier ?? defaultCheckinVerifier(),
        _now = now ?? DateTime.now,
        _contextProvider = contextProvider;

  QrImagePicker picker;
  QrDecoder decoder;
  CheckinVerifier verifier;
  final DateTime Function() _now;
  Future<CheckinContext> Function(String aid)? _contextProvider;

  QrScanPhase _phase = QrScanPhase.idle;
  QrScanPhase get phase => _phase;

  /// 页面是否仍可扫描（识别后暂停，直到 reset）。
  bool _paused = false;
  bool get paused => _paused;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;
  QrInputErrorCode? _inputError;
  QrInputErrorCode? get inputError => _inputError;

  /// 拼图输入的来源，用于测试与 UI。
  QrImageSource? _lastSource;
  QrImageSource? get lastSource => _lastSource;

  List<QrCodeHit> _hits = const <QrCodeHit>[];
  List<QrCodeHit> get hits => List<QrCodeHit>.unmodifiable(_hits);

  QrScanOutcome? _outcome;
  QrScanOutcome? get outcome => _outcome;

  /// 最近一次图片解码结果（含未识别的错误码）。
  QrDecodeResult? _lastDecodeResult;
  QrDecodeResult? get lastDecodeResult => _lastDecodeResult;

  /// 已处理 payload 去重集合（同一会话内不重复触发）。
  final Set<String> _seenPayloads = <String>{};
  Set<String> get seenPayloads => Set<String>.unmodifiable(_seenPayloads);

  /// 已识别次数（用于验证重复 payload 不会重复触发）。
  int _triggerCount = 0;
  int get triggerCount => _triggerCount;
  int _totalTriggers = 0;
  int get totalTriggers => _totalTriggers;
  void resetTriggerStats() { _triggerCount = 0; _totalTriggers = 0; }

  /// 解码回调（每接受一帧结果调用一次）。
  void Function(QrDecodeResult result)? onDecode;

  /// 校验回调（确认后调用一次）。
  void Function(CheckinVerification verification)? onVerification;

  /// 相机开关回调（由 UI 注入；释放时调用 false）。
  Future<void> Function(bool on)? onCameraStateChanged;

  /// 是否可恢复扫描。
  bool get canScan => !_paused && _phase != QrScanPhase.acquiring && _phase != QrScanPhase.decoding;

  @override
  void dispose() {
    _paused = true;
    _hits = const <QrCodeHit>[];
    final cb = onCameraStateChanged;
    onCameraStateChanged = null;
    if (cb != null) {
      // 离开页面释放相机回调；不等待，不抛出。
      unawaited(cb(false).catchError((Object _) {}));
    }
    super.dispose();
  }

  /// 仅重置当前识别结果（例如用户重新扫描），保留已去重的 payload 集。
  void resetResult() {
    _paused = false;
    _phase = QrScanPhase.idle;
    _hits = const <QrCodeHit>[];
    _outcome = null;
    _errorMessage = null;
    _inputError = null;
    notifyListeners();
  }

  /// 完整重置（包括去重集合），用于重新进入扫码页。
  void reset() {
    _seenPayloads.clear();
    resetResult();
  }

  /// 暂停扫描。
  void pause() {
    if (_paused) return;
    _paused = true;
    notifyListeners();
  }

  /// 恢复扫描。
  void resume() {
    if (!_paused) return;
    _paused = false;
    notifyListeners();
  }

  /// 根据图片源获取图片并解码。
  Future<void> acquire(QrImageSource source) async {
    if (!canScan) return;
    _lastSource = source;
    _phase = QrScanPhase.acquiring;
    _errorMessage = null;
    _inputError = null;
    notifyListeners();
    QrPickedImage? picked;
    try {
      picked = switch (source) {
        QrImageSource.gallery => await picker.pickFromGallery(),
        QrImageSource.camera => await picker.capturePhoto(),
        QrImageSource.clipboard => await picker.readClipboardImage(),
      };
    } on QrInputException catch (e) {
      _failInput(e.code, e.userMessage);
      return;
    } on MissingPluginException {
      _failInput(QrInputErrorCode.missingPlugin, '当前平台暂不支持图片来源');
      return;
    } catch (_) {
      _failInput(QrInputErrorCode.unknown, '无法读取图片，请重试');
      return;
    }
    if (picked == null) {
      // 用户取消，不算错误。
      _phase = QrScanPhase.idle;
      notifyListeners();
      return;
    }
    await decodeBytes(picked.bytes, source: source);
  }

  void _failInput(QrInputErrorCode code, String message) {
    _inputError = code;
    _errorMessage = message;
    _phase = QrScanPhase.failed;
    notifyListeners();
  }

  void reportError(String message, {QrInputErrorCode? code}) {
    _inputError = code;
    _errorMessage = message;
    _phase = QrScanPhase.failed;
    notifyListeners();
  }

  /// 处理原始图片字节（相册、相机、剪贴板、拖放共用）。
  Future<QrDecodeResult?> decodeBytes(Uint8List bytes, {QrImageSource? source}) async {
    if (_paused) return null;
    if (bytes.isEmpty) {
      _failInput(QrInputErrorCode.empty, '图片为空');
      return null;
    }
    _lastSource = source ?? _lastSource;
    _phase = QrScanPhase.decoding;
    _errorMessage = null;
    _inputError = null;
    notifyListeners();
    QrDecodeResult result;
    try {
      result = await decoder.decodeBytesAsync(bytes);
    } catch (_) {
      result = const QrDecodeResult(hits: <QrCodeHit>[], error: QrDecodeError.decodeFailed);
    }
    _lastDecodeResult = result;
    onDecode?.call(result);
    return handleDecodeResult(result);
  }

  /// 处理实时相机预览帧的解码结果：未命中时静默继续扫描，命中后走同一识别去重与验证流。
  Future<QrDecodeResult?> handleLiveCameraDecodeResult(QrDecodeResult result) async {
    _lastDecodeResult = result;
    if (_paused || !result.hasHits) return result;
    return handleDecodeResult(result);
  }

  /// 处理解码结果（可由预览帧或测试直接注入）。返回是否产生新的验证结果。
  Future<QrDecodeResult?> handleDecodeResult(QrDecodeResult result) async {
    _lastDecodeResult = result;
    if (_paused) return result;
    if (!result.hasHits) {
      _hits = const <QrCodeHit>[];
      _errorMessage = switch (result.error) {
        QrDecodeError.unsupportedFormat => '不支持该图片格式',
        QrDecodeError.imageTooLarge => '图片尺寸过大，请裁剪后重试',
        _ => '未识别到二维码，请更换图片或调整角度',
      };
      _inputError = null;
      _phase = QrScanPhase.failed;
      notifyListeners();
      return result;
    }
    // 去重：过滤已见过的 payload。
    final fresh = <QrCodeHit>[];
    final inResult = <String>{};
    for (final hit in result.hits) {
      if (_seenPayloads.contains(hit.payload)) continue;
      if (!inResult.add(hit.payload)) continue;
      fresh.add(hit);
    }
    _totalTriggers++;
    if (fresh.isEmpty) {
      // 同一 payload 已在本次会话中处理过：不重复触发，保持暂停并回到等待状态。
      _hits = const <QrCodeHit>[];
      if (!_paused) _phase = QrScanPhase.idle;
      notifyListeners();
      return result;
    }
    _hits = fresh;
    _errorMessage = null;
    if (fresh.length > 1) {
      _paused = true;
      _phase = QrScanPhase.multiple;
      notifyListeners();
      return result;
    }
    await _trigger(fresh.single);
    return result;
  }

  /// 多码时用户选择第 [index] 个候选。
  Future<void> selectHit(int index) async {
    if (index < 0 || index >= _hits.length) return;
    await _trigger(_hits[index]);
  }

  Future<void> _trigger(QrCodeHit hit) async {
    // 识别后立即暂停，避免重复触发。
    _paused = true;
    _triggerCount++;
    final payload = hit.payload;
    if (!_seenPayloads.add(payload)) return;
    final parsed = CheckinCodeParser.parse(payload);
    if (!parsed.isRecognized || parsed.aid == null || parsed.uri == null) {
      final v = CheckinVerification(
        status: CheckinStatus.unknown,
        message: _unknownMessage(parsed.reason),
        recognized: false,
        officialUri: null,
        canOpenOfficialFlow: false,
      );
      _outcome = QrScanOutcome(payload: payload, parsed: parsed, verification: v, hit: hit);
      _phase = QrScanPhase.ready;
      onVerification?.call(v);
      notifyListeners();
      return;
    }
    final aid = parsed.aid!;
    final uri = parsed.uri!;
    CheckinContext ctx;
    try {
      ctx = _contextProvider != null
          ? await _contextProvider!(aid)
          : CheckinContext(now: _now());
    } catch (_) {
      ctx = CheckinContext(now: _now());
    }
    // 本地只做识别与状态判定，绝不自动发起原生签到；nativeWriteVerified 默认 false。
    final v = await verifier.verify(
      aid: aid,
      officialUri: uri,
      context: ctx,
      rawCode: payload,
      confirm: false,
    );
    _outcome = QrScanOutcome(payload: payload, parsed: parsed, verification: v, hit: hit);
    _phase = QrScanPhase.ready;
    onVerification?.call(v);
    notifyListeners();
  }

  String _unknownMessage(CheckinCodeReason? reason) => switch (reason) {
        CheckinCodeReason.insecureScheme => '非官方安全链接',
        CheckinCodeReason.unsupportedScheme => '不支持该二维码内容',
        CheckinCodeReason.notOfficialHost => '非官方签到码',
        CheckinCodeReason.missingActivityId => '签到码缺少活动编号',
        CheckinCodeReason.unsupportedPath => '非官方签到码',
        CheckinCodeReason.empty => '二维码内容为空',
        _ => '无法识别该二维码',
      };

  /// 确认后执行的官方打开动作在 UI 侧通过注入的 launcher 完成；
  /// 此方法只标记当前校验为已确认（不伪造签到成功）。
  void markOpenedOfficialFlow() {
    final o = _outcome;
    if (o == null) return;
    _phase = QrScanPhase.verified;
    notifyListeners();
  }

  /// 相机开关透传。
  Future<void> setTorch(bool on) async {
    try {
      await picker.setTorch(on);
    } catch (_) {
      // 忽略：无闪光灯或平台不支持。
    }
  }
}
