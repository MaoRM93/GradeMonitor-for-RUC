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
            extendBodyBehindAppBar: true,
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Builder(builder: (scrollContext) => SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(24, MediaQuery.paddingOf(scrollContext).top + 12, 24, 24),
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
                )),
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
    final showDesc = desc.isNotEmpty && desc != abstract;
    final scoreParts = <String>[
      if (a.partakeScore != null) '参与分 ${formatActivityScore(a.partakeScore!)}',
      if (a.organizeScore != null) '组织分 ${formatActivityScore(a.organizeScore!)}',
      if (a.prizeScore != null) '奖项分 ${formatActivityScore(a.prizeScore!)}',
    ];
    final title = Text(a.name, style: textTheme.headlineSmall?.copyWith(
      fontWeight: FontWeight.w700, height: 1.27,
    ));
    final deadline = _deadlineText(a);
    final metadata = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title,
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActivityStatusChip(label: activityRegistrationLabel(state), color: activityStateColor(context, state)),
            if (a.category.isNotEmpty) ActivityStatusChip(label: a.category, color: scheme.primary),
            if (controller.monitorEnabled)
              IconButton(
                tooltip: controller.isReminderOn(a.aid) ? '取消提醒' : '设置提醒',
                icon: Icon(controller.isReminderOn(a.aid) ? Icons.notifications_active_rounded : Icons.notifications_none_rounded),
                onPressed: () {
                  controller.setReminder(a.aid, enabled: !controller.isReminderOn(a.aid));
                  if (FeatureGateService.instance.isEnabled(FeatureGateService.flag1118MonitorDevNotice)) {
                    ToastHost().show('紧锣密鼓开发中，敬请期待！');
                  }
                },
              ),
          ],
        ),
        if (conflict == true) _row(context, Icons.warning_amber_rounded, '与已有日程冲突'),
        _row(context, Icons.schedule_rounded, formatBeijingRange(a.startTime, a.endTime)),
        _row(context, Icons.place_outlined, joinActivityMeta([a.location, a.campus])),
        _row(context, Icons.campaign_outlined, a.sponsors),
        if (deadline != '未公布') _row(context, Icons.event_available_outlined, '报名期限 $deadline'),
        if (a.registerCount != null || a.hasReliableRemainder)
          _row(context, Icons.groups_outlined, activityRemainderText(a)),
        if (scoreParts.isNotEmpty)
          _row(context, Icons.stars_rounded, joinActivityMeta([...scoreParts, visibleActivityScoreStatus(a.scoreStatusName)])),
        if (state == RegistrationState.restricted || state == RegistrationState.unknown)
          _row(context, Icons.info_outline_rounded, a.eligibilityNote.isNotEmpty ? a.eligibilityNote : a.registrationMessage),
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
    final poster = a.posterUrl.isEmpty ? null : AspectRatio(
      aspectRatio: 5 / 7,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => showActivityPosterLightbox(context, a, lookup: service.peekPoster,
            fetch: service.isOffline ? null : service.fetchPoster),
        child: ActivityPoster(activity: a, borderRadius: 12, fit: BoxFit.contain),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(builder: (context, constraints) {
          if (poster == null) return metadata;
          if (constraints.maxWidth >= 600) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: metadata),
                const SizedBox(width: 32),
                SizedBox(width: (constraints.maxWidth * .28).clamp(176.0, 250.0), child: poster),
              ],
            );
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            metadata,
            const SizedBox(height: 16),
            Align(alignment: Alignment.center, child: SizedBox(width: 150, child: poster)),
          ]);
        }),
        if (abstract.isNotEmpty || showDesc) const SizedBox(height: 18),
        if (abstract.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('简介', style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(abstract, style: textTheme.bodyMedium?.copyWith(height: 1.6)),
        ],
        if (showDesc) ...[
          const SizedBox(height: 12),
          Text('正文', style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(desc, style: textTheme.bodyMedium?.copyWith(height: 1.6)),
        ],
      ],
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

  Widget _row(BuildContext context, IconData icon, String text) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.4))),
        ],
      ),
    );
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

  bool get _canNativeCancel => activity.isRegistered && controller.nativeEnrollEnabled && service.nativeWritesAvailable;
  bool get _canScan => onScanQr != null && activity.registered && activity.checkinEligible != false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = activity.effectiveRegistrationState;
    final buttons = <Widget>[
      Expanded(
        child: OutlinedButton.icon(
          key: const ValueKey('activity-detail-open-official'),
          onPressed: () => onOpenOfficial(activity.aid),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: const Text('在学务中心中查看', maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
      if (_canScan) ...[
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => onScanQr!(activity.aid),
            icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
            label: const Text('扫码签到', maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
      ],
      if (state == RegistrationState.available || state == RegistrationState.notOpen || state == RegistrationState.full) ...[
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton(
            key: const ValueKey('activity-detail-primary-action'),
            onPressed: () => _primary(context, state),
            child: Text(_primaryLabel(state), maxLines: 1, overflow: TextOverflow.ellipsis),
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
            child: const Text('退报', maxLines: 1, overflow: TextOverflow.ellipsis),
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
        return controller.isReminderOn(activity.aid) ? '已设余位提醒' : '满员 余位提醒';
      case RegistrationState.notOpen:
        return controller.isReminderOn(activity.aid) ? '已设提醒' : '未开放 提醒我';
      default:
        return '立即报名';
    }
  }

  Future<void> _primary(BuildContext context, RegistrationState state) async {
    if (state != RegistrationState.available) {
      if (controller.monitorEnabled) {
        final on = controller.isReminderOn(activity.aid);
        controller.setReminder(activity.aid, enabled: !on);
      }
      if (FeatureGateService.instance.isEnabled(FeatureGateService.flag1118MonitorDevNotice)) {
        ToastHost().show('紧锣密鼓开发中，敬请期待！');
      }
      return;
    }
    final result = await controller.register(activity);
    ToastHost().show(result.message);
    if (result.isUnsupported) {
      onOpenOfficial(activity.aid);
    }
  }

  Future<void> _confirmCancel(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认退报？'),
        content: Text('退报 ${activity.name} 后，名额可能被他人取得。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('确认退报')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final result = await controller.cancel(activity);
    ToastHost().show(result.message);
    if (result.isUnsupported) onOpenOfficial(activity.aid);
  }
}
