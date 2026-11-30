import '../../backend/local_backend.dart';
import '../logger/app_logger.dart';

/// 进程内纯 Dart 后端生命周期管理
///
/// 替代原 Python uvicorn 子进程拉起、端口查杀与 5 秒健康检查轮询；
/// App 启动时毫秒级初始化内存缓存、监控服务与远程开关定时拉取。
class BackendService {
  static final BackendService _instance = BackendService._();
  factory BackendService() => _instance;
  BackendService._();

  final _log = AppLogger('backend_svc');

  bool get isStarted => LocalBackend.instance.isStarted;

  /// 启动进程内后端服务
  Future<void> start() async {
    if (LocalBackend.instance.isStarted) return;
    try {
      await LocalBackend.instance.start();
    } catch (e, stack) {
      _log.error('启动进程内后端服务失败', e, stack);
    }
  }

  /// 停止进程内后端服务
  Future<void> stop() async {
    if (!LocalBackend.instance.isStarted) return;
    try {
      await LocalBackend.instance.stop();
    } catch (e, stack) {
      _log.error('停止进程内后端服务异常', e, stack);
    }
  }
}
