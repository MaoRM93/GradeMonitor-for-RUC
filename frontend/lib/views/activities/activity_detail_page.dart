import '../../widgets/secondary_app_bar.dart';
import 'package:flutter/material.dart';
import '../../widgets/toast_host.dart';

import '../../backend/service/activities/activity_models.dart';
import '../../backend/service/activities/activity_parser.dart';
import '../../backend/service/activities/activity_service.dart';
import '../../backend/service/activities/activity_time.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/platform_info.dart';
import '../../providers/activities_provider.dart';
import 'activity_common_widgets.dart';
import 'activity_detail_layout.dart';

/// 独立活动详情页，保留列表筛选与滚动位置。
class ActivityDetailPage extends StatelessWidget {
  const ActivityDetailPage({
    super.key,
    required this.activity,
    required this.controller,
    required this.service,
    required this.onOpenOfficial,
    this.onScanQr,
  });

  final SchoolActivity activity;
  final ActivityController controller;
  final ActivityService service;
  final void Function(String aid) onOpenOfficial;
  final void Function(String aid)? onScanQr;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller.listenable,
      builder: (context, _) {
        SchoolActivity current = activity;
        for (final a in controller.current.activities) {
          if (a.aid == activity.aid) {
            current = a;
            break;
          }
        }
        final compact = isCompactLayout(context);
        return ActivityPosterCacheScope(
          lookup: service.peekPoster,
          fetch: service.isOffline ? null : service.fetchPoster,
          child: Scaffold(
            appBar: const SecondaryAppBar(title: '活动详情'),
            extendBodyBehindAppBar: false,
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Builder(
                    builder: (scrollContext) => SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        24,
                        MediaQuery.paddingOf(scrollContext).top + 12,
                        24,
                        24,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1000),
                          child: ActivityDetailContent(
                            key: const ValueKey('activity-detail-content'),
                            activity: current,
                            controller: controller,
                            service: service,
                            onOpenOfficial: onOpenOfficial,
                            onScanQr: onScanQr,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (compact)
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      child: _ActivityDetailActionRow(
                        activity: current,
                        controller: controller,
                        service: service,
                        onOpenOfficial: onOpenOfficial,
                        onScanQr: onScanQr,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 详情正文：海报、时间地点、主办方、报名期限、余位、积分与奖项、冲突、简介/正文去重。
class ActivityDetailContent extends StatelessWidget {
  const ActivityDetailContent({
    super.key,
    required this.activity,
    required this.controller,
    required this.service,
    this.onOpenOfficial,
    this.onScanQr,
  });

  final SchoolActivity activity;
  final ActivityController controller;
  final ActivityService service;
  final void Function(String aid)? onOpenOfficial;
  final void Function(String aid)? onScanQr;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final a = activity;
    final state = a.effectiveRegistrationState;
    final conflictEnabled = FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1111ConflictDetection,
    );
    final conflict = conflictEnabled ? service.conflictFor(a) : null;
    final abstract = a.abstractText.trim();
    // 详情正文经 sanitizeActivityHtml 清洗后仍含 HTML 标签，纯文本渲染前剥离标签防止出现原始 <p> 标记。
    final desc = stripActivityHtml(a.description).trim();
    final scoreParts = <String>[
      if (a.partakeScore != null) '参与分 ${formatActivityScore(a.partakeScore!)}',
      if (a.organizeScore != null)
        '组织分 ${formatActivityScore(a.organizeScore!)}',
      if (a.prizeScore != null) '奖项分 ${formatActivityScore(a.prizeScore!)}',
    ];

    final deadline = _deadlineText(a);
    final metadata = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          a.name,
          style: textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w500,
            height: 1.27,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActivityStatusChip(
              label: activityRegistrationLabel(state),
              color: activityStateColor(context, state),
            ),
            if (a.category.isNotEmpty)
              ActivityStatusChip(label: a.category, color: scheme.primary),
          ],
        ),
        if (conflict == true)
          ActivityDetailInfoRow(
            icon: Icons.warning_amber_rounded,
            text: '与已有日程冲突',
          ),
        ActivityDetailInfoRow(
          icon: Icons.schedule_rounded,
          text: formatBeijingRange(a.startTime, a.endTime),
        ),
        ActivityDetailInfoRow(
          icon: Icons.place_outlined,
          text: joinActivityMeta([a.location, a.campus]),
        ),
        ActivityDetailInfoRow(icon: Icons.campaign_outlined, text: a.sponsors),
        if (deadline != '未公布')
          ActivityDetailInfoRow(
            icon: Icons.event_available_outlined,
            text: '报名期限 $deadline',
          ),
        if (a.registerCount != null || a.hasReliableRemainder)
          ActivityDetailInfoRow(
            icon: Icons.groups_outlined,
            text: activityRemainderText(a),
          ),
        if (scoreParts.isNotEmpty)
          ActivityDetailInfoRow(
            icon: Icons.stars_rounded,
            text: joinActivityMeta([
              ...scoreParts,
              visibleActivityScoreStatus(a.scoreStatusName),
            ]),
          ),
        if (state == RegistrationState.restricted ||
            state == RegistrationState.unknown)
          ActivityDetailInfoRow(
            icon: Icons.info_outline_rounded,
            text: a.eligibilityNote.isNotEmpty
                ? a.eligibilityNote
                : a.registrationMessage,
          ),
        if (!isCompactLayout(context) && onOpenOfficial != null) ...[
          const SizedBox(height: 18),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: _ActivityDetailActionRow(
              activity: a,
              controller: controller,
              service: service,
              onOpenOfficial: onOpenOfficial!,
              onScanQr: onScanQr,
            ),
          ),
        ],
      ],
    );
    return ActivityDetailLayout(
      posterUrl: a.posterUrl,
      showPosterPlaceholder: true,
      metadata: metadata,
      abstractText: abstract,
      descriptionText: desc,
      lookupPoster: service.peekPoster,
      fetchPoster: service.isOffline ? null : service.fetchPoster,
    );
  }

  String _deadlineText(SchoolActivity a) {
    final start = a.registrationStart;
    final end = a.registrationEnd;
    final s = start == null ? '' : formatBeijingDateTime(start);
    final e = end == null ? '' : formatBeijingDateTime(end);
    if (s.isEmpty && e.isEmpty) return '未公布';
    if (s.isEmpty) return '至 $e';
    if (e.isEmpty) return '$s 起';
    return '$s 至 $e';
  }
}

/// 活动详情操作按钮行（桌面端内嵌于详情正文，移动端位于底部无底栏安全区）。
class _ActivityDetailActionRow extends StatelessWidget {
  const _ActivityDetailActionRow({
    required this.activity,
    required this.controller,
    required this.service,
    required this.onOpenOfficial,
    this.onScanQr,
  });

  final SchoolActivity activity;
  final ActivityController controller;
  final ActivityService service;
  final void Function(String aid) onOpenOfficial;
  final void Function(String aid)? onScanQr;

  bool get _canNativeCancel =>
      activity.isRegistered &&
      service.nativeWritesAvailable;
  bool get _canScan =>
      onScanQr != null &&
      activity.registered &&
      activity.checkinEligible != false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = activity.effectiveRegistrationState;
    final buttons = <Widget>[
      if (!activity.isRegistered)
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey('activity-detail-open-official'),
            onPressed: () => onOpenOfficial(activity.aid),
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: const Text(
              '在学务中心中查看',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      if (_canScan) ...[
        if (!activity.isRegistered) const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => onScanQr!(activity.aid),
            icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
            label: const Text(
              '扫码签到',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
      if (state == RegistrationState.available ||
          state == RegistrationState.notOpen ||
          state == RegistrationState.full) ...[
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton(
            key: const ValueKey('activity-detail-primary-action'),
            onPressed: () => _primary(context, state),
            child: Text(
              _primaryLabel(state),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
      if (_canNativeCancel) ...[
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton(
            key: const ValueKey('activity-detail-cancel'),
            onPressed: () => _confirmCancel(context),
            style: FilledButton.styleFrom(backgroundColor: scheme.error),
            child: const Text(
              '退报',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
    ];
    return Row(children: buttons);
  }

  String _primaryLabel(RegistrationState state) {
    switch (state) {
      case RegistrationState.available:
        return '立即报名';
      case RegistrationState.full:
        return controller.isWaitlistOn(activity.aid) ? '候补提醒中' : '候补提醒';
      case RegistrationState.notOpen:
        return controller.isReminderOn(activity.aid) ? '已设提醒' : '未开放 提醒我';
      default:
        return '立即报名';
    }
  }

  Future<void> _primary(BuildContext context, RegistrationState state) async {
    if (state != RegistrationState.available) {
      await toggleLectureReminder(context, controller, activity);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认报名？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(activity.name, style: const TextStyle(fontWeight: FontWeight.w500)),
            const SizedBox(height: 8),
            Text('时间：${activity.startTime?.toLocal().toString().substring(0, 16) ?? '待定'}'),
            const SizedBox(height: 4),
            Text('地点：${activity.location.isEmpty ? '待定' : activity.location}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认报名'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final result = await controller.register(activity);
    ToastHost().show(result.message);
  }

  Future<void> _confirmCancel(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认退报？'),
        content: Text('退报 ${activity.name} 后，名额可能被他人取得。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认退报'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final result = await controller.cancel(activity);
    ToastHost().show(result.message);
  }
}

Future<void> toggleLectureReminder(BuildContext context, ActivityController controller, SchoolActivity activity) async {
    if (!controller.monitorEnabled) {
      ToastHost().show('讲座订阅提醒暂未开启');
      return;
    }
    if (activity.effectiveRegistrationState == RegistrationState.full) {
      if (controller.isWaitlistOn(activity.aid)) {
        controller.removeWaitlist(activity.aid);
        ToastHost().show('已取消候补提醒');
        return;
      }
      final count = controller.waitlistItems.length;
      if (count >= 2) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('候补数量已达上限'),
            content: const Text('每人最多同时候补2个讲座，请先取消已有候补。'),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('开启候补提醒'),
          content: Text(
            '系统将在每天08:30—18:30期间，每30分钟检查一次剩余名额，有余位时通知您。\n\n'
            '候补提醒不会自动报名，也不保证获得名额。\n\n'
            '当前候补数量：$count/2',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('确认'),
            ),
          ],
        ),
      );
      if (ok == true) {
        final added = controller.addWaitlist(activity);
        ToastHost().show(added ? '已开启候补提醒' : '每人最多同时候补2个讲座，请先取消已有候补。');
      }
      return;
    }
    final on = controller.isReminderOn(activity.aid);
    controller.setReminder(activity.aid, enabled: !on);
    ToastHost().show(on ? '已取消讲座提醒' : '已开启讲座提醒');
}
