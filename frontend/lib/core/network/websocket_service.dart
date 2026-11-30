import 'dart:async';
import '../../backend/local_backend.dart';
import '../logger/app_logger.dart';

/// 实时事件类型（保持原 WebSocket 事件契约不变）
enum WsEventType {
  connected,
  gradesChanged,
  rankChanged,
  showNotification,
  unknown,
}

/// 实时事件
class WsEvent {
  final WsEventType type;
  final Map<String, dynamic> data;

  const WsEvent({required this.type, required this.data});

  factory WsEvent.fromJson(Map<String, dynamic> json) {
    final typeStr = json['type'] as String? ?? '';
    WsEventType type;
    switch (typeStr) {
      case 'connected':
        type = WsEventType.connected;
      case 'grades_changed':
        type = WsEventType.gradesChanged;
      case 'rank_changed':
        type = WsEventType.rankChanged;
      case 'show_notification':
        type = WsEventType.showNotification;
      default:
        type = WsEventType.unknown;
    }
    return WsEvent(type: type, data: json);
  }
}

/// 进程内事件总线适配器（原 WebSocketService）
///
/// 直接订阅 [LocalBackend.instance.events]，不再建立 127.0.0.1:18923
/// WebSocket 连接或进行断线重连轮询；对外接口与 [WsEvent] 语义完全不变。
class WebSocketService {
  StreamSubscription<Map<String, dynamic>>? _subscription;
  final StreamController<WsEvent> _eventController =
      StreamController<WsEvent>.broadcast();

  Stream<WsEvent> get eventStream => _eventController.stream;

  bool _isConnected = false;
  bool get isConnected => _isConnected;

  final _log = AppLogger('websocket');

  /// 订阅进程内事件流
  void connect() {
    if (_isConnected) return;
    _isConnected = true;
    _subscription = LocalBackend.instance.events.listen(
      (payload) {
        final event = WsEvent.fromJson(payload);
        _log.debug('收到事件: ${event.type.name}');
        if (!_eventController.isClosed) {
          _eventController.add(event);
        }
      },
      onError: (Object error) {
        _log.warning('进程内事件流异常: $error');
      },
    );
    _log.info('进程内事件总线已连接');
    if (!_eventController.isClosed) {
      _eventController.add(
        const WsEvent(
          type: WsEventType.connected,
          data: <String, dynamic>{'type': 'connected', 'message': '已连接'},
        ),
      );
    }
  }

  /// 取消订阅
  void disconnect() {
    if (!_isConnected && _subscription == null) return;
    _log.info('进程内事件总线主动断开');
    _subscription?.cancel();
    _subscription = null;
    _isConnected = false;
  }

  /// 释放资源
  void dispose() {
    disconnect();
    _eventController.close();
  }
}
