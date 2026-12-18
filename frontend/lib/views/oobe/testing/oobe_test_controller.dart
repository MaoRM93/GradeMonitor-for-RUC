import 'package:flutter/foundation.dart';

import '../../../../backend/storage/app_prefs_storage.dart';
import '../models/oobe_models.dart';

/// 测试开关与预览会话的隔离控制器。
///
/// - 只有总开关 [isEnabled] 会写入本地 app_prefs.json，默认 false。
/// - “立即预览”是瞬时操作：只在内存中排队，打开选择器即自动复位，从不落盘。
/// - 不读取、不修改正式 OOBE 状态，不触碰其他 Flag、主题、通知或账号。
class OobeTestController extends ChangeNotifier {
  OobeTestController._();
  static final OobeTestController instance = OobeTestController._();

  /// app_prefs.json 中的本地键，与 Feature Gate 远程协议无关。
  static const String enabledPrefKey = 'oobe_test_enabled';

  final OobeTestSessionState session = OobeTestSessionState();

  bool _enabled = false;
  bool _requestPending = false;
  bool _chooserOpen = false;
  bool _disposed = false;

  bool get isEnabled => _enabled;

  /// 立即预览开关当前显示值；触发后由消费方复位。
  bool get immediatePreview => _requestPending;

  bool get requestPending => _requestPending;
  bool get previewRunning => session.previewRunning;

  /// 读取本地持久化值，默认 false；外部远端配置无法写入这个键。
  void load() {
    if (_chooserOpen || _requestPending || previewRunning) return;
    AppPrefsStorage.reload();
    _enabled = AppPrefsStorage.readBool(enabledPrefKey, fallback: false);
    _requestPending = false;
    _chooserOpen = false;
    _safeNotify();
  }

  void setEnabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    AppPrefsStorage.write(enabledPrefKey, value);
    if (!value) {
      _requestPending = false;
      _chooserOpen = false;
      // 立即清理当前测试会话；若预览页面正在显示，generation 变化会令其关闭。
      session.clear();
      session.enabled = false;
    } else {
      session.enabled = true;
    }
    _safeNotify();
  }

  /// “立即预览”被打开时调用。总开关关闭、已打开或正在预览时拒绝。
  /// 成功后请求进入排队，调用 [consumeImmediatePreview] 展示选择器并复位。
  bool requestPreview() {
    if (!_enabled || session.previewRunning || _requestPending || _chooserOpen)
      return false;
    _requestPending = true;
    _safeNotify();
    return true;
  }

  /// 选择器已打开：立即预览自动复位并锁定选择器，防止快速点击重复打开。
  bool consumeImmediatePreview() {
    if (!_enabled || !_requestPending || session.previewRunning) return false;
    _requestPending = false;
    _chooserOpen = true;
    _safeNotify();
    return true;
  }

  /// 选择器关闭（包括点击外部或返回）。若用户选择了模式则由 [beginPreview] 处理。
  void closeChooser() {
    if (!_chooserOpen) return;
    _chooserOpen = false;
    _requestPending = false;
    _safeNotify();
  }

  /// 进入一次独立测试会话。测试状态仅保存在内存中。
  void beginPreview(OobeMode mode) {
    if (!_enabled) return;
    _requestPending = false;
    _chooserOpen = false;
    session.enabled = true;
    session.beginPreview(mode);
    _safeNotify();
  }

  /// 退出预览，无论正常结束还是异常都恢复瞬时控件。
  void finishPreview() {
    _requestPending = false;
    _chooserOpen = false;
    if (session.previewRunning) session.finishPreview();
    _safeNotify();
  }

  /// 仅用于单元测试：丢弃内存状态后重新读取本地持久化。
  @visibleForTesting
  void resetForTest() {
    session.clear();
    _enabled = false;
    _requestPending = false;
    _chooserOpen = false;
    load();
    session.enabled = _enabled;
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    session.dispose();
    super.dispose();
  }
}
