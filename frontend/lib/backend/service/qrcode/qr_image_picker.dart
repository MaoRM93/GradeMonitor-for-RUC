/// 二维码图片输入抽象：相册选图、临时拍照、剪贴板图片。
///
/// 真实平台通过 [QrPlatformInput] 的 MethodChannel 与原生桥通信；未注册插件的
/// 平台（例如 Linux 桌面、单元测试）会抛出 [QrInputException]，调用方降级展示提示。
library;

import 'dart:convert' show base64Decode;
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// 图片来源。
enum QrImageSource { gallery, camera, clipboard }

/// 输入错误类别。
enum QrInputErrorCode {
  /// 用户在系统选择器中取消（一般不抛出，直接返回 null）。
  cancelled,

  /// 当前平台不支持该来源（例如桌面平台的相机拍照）。
  unsupported,

  /// 权限被拒绝。
  permissionDenied,

  /// 设备没有可用相机。
  noCamera,

  /// 原生桥未注册（MissingPluginException）。
  missingPlugin,

  /// 原生返回的数据无法读取或不是图片。
  unreadable,

  /// 原生返回空数据。
  empty,

  /// 其他未知错误。
  unknown,
}

/// 输入异常，携带可展示的简短信息。
class QrInputException implements Exception {
  const QrInputException(this.code, [this.message]);

  final QrInputErrorCode code;
  final String? message;

  /// 适合直接展示给用户的短文案。
  String get userMessage {
    if (message != null && message!.isNotEmpty) return message!;
    return switch (code) {
      QrInputErrorCode.cancelled => '已取消',
      QrInputErrorCode.unsupported => '当前平台暂不支持该方式',
      QrInputErrorCode.permissionDenied => '未获得相机权限',
      QrInputErrorCode.noCamera => '未检测到可用相机',
      QrInputErrorCode.missingPlugin => '当前平台暂不支持图片输入',
      QrInputErrorCode.unreadable => '无法读取该图片',
      QrInputErrorCode.empty => '未获取到图片',
      QrInputErrorCode.unknown => '图片输入失败，请重试',
    };
  }

  @override
  String toString() => 'QrInputException($code, $message)';
}

/// 已选择的图片字节。
class QrPickedImage {
  const QrPickedImage({
    required this.bytes,
    required this.source,
    this.name,
  });

  final Uint8List bytes;
  final QrImageSource source;
  final String? name;
}

/// 已启动的移动端实时相机预览会话信息。
class QrCameraPreview {
  const QrCameraPreview({
    required this.textureId,
    required this.width,
    required this.height,
    this.quarterTurns = 0,
    this.torchAvailable = false,
  });

  final int textureId;
  final int width;
  final int height;
  final int quarterTurns;
  final bool torchAvailable;
}

/// 相机实时灰度预览帧（YUV Y 平面）。
class QrCameraFrame {
  const QrCameraFrame({
    required this.grayBytes,
    required this.width,
    required this.height,
  });

  final Uint8List grayBytes;
  final int width;
  final int height;
}

/// 移动端实时相机预览与取帧能力（可选实现，桌面端或旧假实现可不实现）。
abstract interface class QrLiveCameraInput {
  Future<QrCameraPreview?> startCameraPreview();
  Future<QrCameraFrame?> acquireCameraFrame();
  Future<void> stopCameraPreview();
}

/// 图片输入抽象。
abstract class QrImagePicker {
  /// 从相册或文件选择器选择单张图片；取消返回 null。
  Future<QrPickedImage?> pickFromGallery();

  /// 用相机拍照一张图片；桌面平台抛出 unsupported。
  Future<QrPickedImage?> capturePhoto();

  /// 读取剪贴板中的图片；没有图片时返回 null 或抛出 unreadable。
  Future<QrPickedImage?> readClipboardImage();

  /// 控制手电筒（仅移动端相机可用）；不支持时返回 false。
  Future<bool> setTorch(bool on);
}

/// 平台通道封装。通道名 grademonitor/qr_input。
///
/// 约定（详见原生桥文件注释）：
/// - pickImage / capturePhoto / readClipboardImage 返回 Map：
///   {bytes: Uint8List, name: String?, mime: String?}，取消返回 null。
/// - 失败抛出 PlatformException(code, message)，code 取 permissionDenied /
///   unsupported / noCamera / unreadable / empty 等。
/// - setTorch 参数 {on: bool}，返回 bool。
class QrPlatformInput implements QrImagePicker, QrLiveCameraInput {
  QrPlatformInput({MethodChannel? channel}) : _channel = channel ?? channelDefault;

  static const String channelName = 'grademonitor/qr_input';
  static const MethodChannel channelDefault = MethodChannel(channelName);

  final MethodChannel _channel;

  Future<Map<String, dynamic>?> _invoke(String method) async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(method);
      if (raw == null) return null;
      return raw.cast<String, dynamic>();
    } on MissingPluginException {
      throw const QrInputException(QrInputErrorCode.missingPlugin);
    } on PlatformException catch (e) {
      throw QrInputException(_mapErrorCode(e.code), e.message);
    } on FormatException catch (e) {
      throw QrInputException(QrInputErrorCode.unreadable, e.message);
    }
  }

  static QrInputErrorCode _mapErrorCode(String code) {
    return switch (code) {
      'cancelled' || 'canceled' => QrInputErrorCode.cancelled,
      'unsupported' || 'NOT_SUPPORTED' => QrInputErrorCode.unsupported,
      'permissionDenied' || 'PERMISSION_DENIED' => QrInputErrorCode.permissionDenied,
      'noCamera' || 'NO_CAMERA' => QrInputErrorCode.noCamera,
      'unreadable' || 'UNREADABLE' => QrInputErrorCode.unreadable,
      'empty' || 'EMPTY' => QrInputErrorCode.empty,
      _ => QrInputErrorCode.unknown,
    };
  }

  Uint8List? _bytesOf(Map<String, dynamic> map) {
    final dynamic data = map['bytes'];
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    if (data is List) return Uint8List.fromList(data.cast<int>());
    if (data is String) {
      // 兼容原生桥返回 base64 字符串的实现。
      return base64Decode(data);
    }
    return null;
  }

  Future<QrPickedImage?> _pick(String method, QrImageSource source) async {
    final map = await _invoke(method);
    if (map == null) return null;
    final bytes = _bytesOf(map);
    if (bytes == null || bytes.isEmpty) {
      throw const QrInputException(QrInputErrorCode.empty);
    }
    return QrPickedImage(
      bytes: bytes,
      source: source,
      name: map['name'] is String ? map['name'] as String : null,
    );
  }

  @override
  Future<QrPickedImage?> pickFromGallery() => _pick('pickImage', QrImageSource.gallery);

  @override
  Future<QrPickedImage?> capturePhoto() => _pick('capturePhoto', QrImageSource.camera);

  @override
  Future<QrPickedImage?> readClipboardImage() async {
    try {
      final map = await _invoke('readClipboardImage');
      if (map == null) return null;
      final bytes = _bytesOf(map);
      if (bytes == null || bytes.isEmpty) {
        throw const QrInputException(QrInputErrorCode.unreadable, '剪贴板中没有图片');
      }
      return QrPickedImage(bytes: bytes, source: QrImageSource.clipboard, name: map['name'] as String?);
    } on QrInputException catch (e) {
      if (e.code == QrInputErrorCode.empty) {
        throw QrInputException(QrInputErrorCode.unreadable, e.message ?? '剪贴板中没有图片');
      }
      rethrow;
    }
  }

  @override
  Future<bool> setTorch(bool on) async {
    try {
      final result = await _channel.invokeMethod<bool>('setTorch', <String, Object?>{'on': on});
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<QrCameraPreview?> startCameraPreview() async {
    final map = await _invoke('startCameraPreview');
    if (map == null) return null;
    final textureId = (map['textureId'] as num?)?.toInt();
    final width = (map['width'] as num?)?.toInt();
    final height = (map['height'] as num?)?.toInt();
    if (textureId == null || textureId < 0 || width == null || height == null) {
      return null;
    }
    return QrCameraPreview(
      textureId: textureId,
      width: width,
      height: height,
      quarterTurns: (map['quarterTurns'] as num?)?.toInt() ?? 0,
      torchAvailable: map['torchAvailable'] == true,
    );
  }

  @override
  Future<QrCameraFrame?> acquireCameraFrame() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('acquireCameraFrame');
      if (raw == null) return null;
      final map = raw.cast<String, dynamic>();
      final bytes = _bytesOf(map);
      final width = (map['width'] as num?)?.toInt();
      final height = (map['height'] as num?)?.toInt();
      if (bytes == null || bytes.isEmpty || width == null || height == null) {
        return null;
      }
      return QrCameraFrame(grayBytes: bytes, width: width, height: height);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> stopCameraPreview() async {
    try {
      await _channel.invokeMethod<void>('stopCameraPreview');
    } on MissingPluginException {
      // 忽略：测试或桌面环境无原生通道。
    } on PlatformException {
      // 忽略：关闭清理时不抛出。
    }
  }
}

extension QrPlatformDropListener on QrPlatformInput {
  /// 桌面端原生拖放：原生桥把文件字节通过通道回传 onFileDropped 方法。
  /// 未注册插件时静默忽略。返回是否注册成功。
  static bool listen(void Function(Uint8List bytes) onBytes) {
    try {
      QrPlatformInput.channelDefault.setMethodCallHandler((MethodCall call) async {
        final dynamic args = call.arguments;
        if (call.method != 'onFileDropped') return null;
        try {
          if (args is Map) {
            final dynamic data = args['bytes'];
            if (data is Uint8List) {
              onBytes(data);
            } else if (data is List<int>) {
              onBytes(Uint8List.fromList(data));
            } else if (data is String) {
              onBytes(base64Decode(data));
            }
          }
        } catch (_) {
          // 拖放数据无效时忽略，不影响正常扫描。
        }
        return null;
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  static void stop() {
    try {
      QrPlatformInput.channelDefault.setMethodCallHandler(null);
    } catch (_) {
      // 忽略：测试环境无原生通道。
    }
  }
}

/// 桌面端原生拖放协议：原生注册拖拽目标后，可经同一通道调用 Dart 侧回调。
class QrDropHandler {
  QrDropHandler._();

  static final QrDropHandler _instance = QrDropHandler._();
  factory QrDropHandler() => _instance;

  static void Function(Uint8List bytes)? _listener;

  /// 由原生/Flutter 层在收到文件拖入后调用；bytes 为图片原始字节。
  void onFileDropped(Uint8List bytes) {
    _listener?.call(bytes);
  }

  /// 设置拖放回调；传 null 解除。
  void setListener(void Function(Uint8List bytes)? listener) {
    _listener = listener;
  }
}
