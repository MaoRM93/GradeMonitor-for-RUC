/// 自动静默续期的重登节流器。
///
/// 目标：会话提前失效时不再弹验证码，而是用已保存密码 + 本地验证码识别
/// 重建会话。这条路径会消耗学校账号的登录次数，所以必须限流：
/// 同一账号 10 分钟内最多一次、1 小时内最多 6 次。
///
/// 本文件只做计数，不含任何网络或存储依赖，避免与
/// `unified_auth_service.dart` / `login_manager.dart` 形成循环引用。
library;

/// 单账号重登闸门。
class RenewalGate {
  RenewalGate({
    this.minGap = const Duration(minutes: 10),
    this.maxPerHour = 6,
  });

  /// 两次尝试之间的最小间隔。
  final Duration minGap;

  /// 一小时内允许的最大尝试次数。
  final int maxPerHour;

  final Map<String, DateTime> _last = <String, DateTime>{};
  final Map<String, List<DateTime>> _history = <String, List<DateTime>>{};

  /// 现在是否允许为 [account] 再尝试一次。
  bool allows(String account, DateTime now) {
    if (account.isEmpty) return false;
    final last = _last[account];
    if (last != null && now.difference(last) < minGap) return false;
    final recent = _history[account];
    if (recent == null) return true;
    recent.removeWhere((t) => now.difference(t) > const Duration(hours: 1));
    return recent.length < maxPerHour;
  }

  /// 记一次尝试（无论成败，都算已消耗配额）。
  void note(String account, DateTime now) {
    if (account.isEmpty) return;
    _last[account] = now;
    (_history[account] ??= <DateTime>[]).add(now);
  }

  /// 清空计数（退出登录、切换账号、测试）。
  void reset() {
    _last.clear();
    _history.clear();
  }
}

/// 数智人大与微人大各自的闸门（两平台互不占用配额）。
class SilentRenewal {
  SilentRenewal._();

  static final SilentRenewal instance = SilentRenewal._();

  final RenewalGate my = RenewalGate();
  final RenewalGate v = RenewalGate();

  void reset() {
    my.reset();
    v.reset();
  }
}
