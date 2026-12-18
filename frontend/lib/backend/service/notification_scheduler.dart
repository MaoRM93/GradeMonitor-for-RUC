/// 通知延迟调度器：统一管理跨轮次延迟通知的合并、取消与有效性校验。
library;

import 'dart:async';

/// 管理可取消延迟通知的调度器（进程内单例）。
class NotificationScheduler {
  NotificationScheduler._();

  static final NotificationScheduler instance = NotificationScheduler._();

  Timer? _delayedRankTimer;

  /// 当前是否存在待触发的延迟排名通知。
  bool get hasPendingDelayedRank =>
      _delayedRankTimer != null && _delayedRankTimer!.isActive;

  /// 调度排名通知：若本轮刚发送过出分通知，则在满足 [targetDelay] 后再发送，
  /// 发送前通过 [isStillValid] 校验会话、账号与缓存版本；重复调度会自动合并取消前一次。
  void scheduleDelayedRank({
    required DateTime? gradesNotifiedAt,
    required Duration targetDelay,
    required bool Function() isStillValid,
    required void Function() sendRank,
  }) {
    cancelDelayedRank();
    if (!isStillValid()) return;

    if (gradesNotifiedAt != null) {
      final remaining = targetDelay - DateTime.now().difference(gradesNotifiedAt);
      if (remaining > Duration.zero) {
        _delayedRankTimer = Timer(remaining, () {
          _delayedRankTimer = null;
          if (!isStillValid()) return;
          sendRank();
        });
        return;
      }
    }

    sendRank();
  }

  /// 取消待发送的延迟排名通知。
  void cancelDelayedRank() {
    _delayedRankTimer?.cancel();
    _delayedRankTimer = null;
  }

  /// 取消全部由调度器托管的待执行通知。
  void cancelAll() {
    cancelDelayedRank();
  }
}
