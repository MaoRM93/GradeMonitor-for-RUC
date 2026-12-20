import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../backend/service/activities/activity_parser.dart';
import '../../backend/service/career_lectures/career_lecture_models.dart';
import '../../backend/service/career_lectures/career_lecture_service.dart';
import '../../core/service/platform_info.dart';
import '../../providers/career_lectures_provider.dart';
import '../../widgets/secondary_app_bar.dart';
import '../../widgets/toast_host.dart';
import '../activities/activity_card_layout.dart';
import '../activities/activity_common_widgets.dart';
import '../activities/activity_detail_layout.dart';

/// 职业平台只读入口。浏览、登录、报名和签到均由官网负责。
Future<bool> launchCareerLectureOfficial(String id) async {
  try {
    return await launchUrl(
      careerLectureOfficialUri(id),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    return false;
  }
}

/// 职业讲座列表。控制器由学务中心持有；首次请求在真正进入本页时由外层触发。
class CareerLecturesTab extends StatelessWidget {
  const CareerLecturesTab({
    super.key,
    required this.controller,
    this.onOpenOfficial,
    this.onLogin,
    this.onOpenDetail,
  });

  final CareerLectureController controller;

  final VoidCallback? onLogin;
  final ValueChanged<String>? onOpenOfficial;

  /// 自定义活动详情页打开回调；为空时回退至只读详情页。
  final ValueChanged<CareerLecture>? onOpenDetail;

  @override
  Widget build(BuildContext context) {
    // 使用职业平台自己的内存缓存，不能继承学务海报的查找与加载函数。
    final cache = controller.service;
    return AnimatedBuilder(
      animation: controller.listenable,
      builder: (context, _) {
        final state = controller.current;
        if (state.loading || (state.page == 0 && state.error == null)) {
          return const Center(child: CircularProgressIndicator());
        }
        if (!state.hasData) {
          final failure = state.error;
          if (failure != null) {
            if (failure.accessBlocked) {
              final login = failure.kind == CareerLectureFailureKind.auth;
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        login
                            ? '微人大登录或职业平台授权已失效，请连接校园网或校园 VPN 后重新登录。'
                            : '无法在线验证微人大身份。请连接校园网或校园 VPN 后重试。',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: login && onLogin != null
                            ? onLogin
                            : () => unawaited(controller.retry()),
                        child: Text(login && onLogin != null ? '重新登录' : '重试'),
                      ),
                    ],
                  ),
                ),
              );
            }
            return _CareerFailureState(
              onLogin: onLogin,
              onRetry: () => unawaited(controller.retry()),
              onOpenOfficial: () => _openOfficial(context, ''),
            );
          }
          return _CareerEmptyState(
            keyword: state.keyword,
            onClearSearch: () => controller.search(''),
          );
        }
        final hPad = isCompactLayout(context) ? 16.0 : 28.0;
        return ActivityPosterCacheScope(
          lookup: cache.peekPoster,
          fetch: cache.fetchPoster,
          revision: state.records,
          child: CustomScrollView(
            key: const ValueKey('career-lectures-scroll'),
            slivers: [
              if (state.error != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 8),
                    child: _CareerFailureState(
                      key: const ValueKey('career-error-notice'),
                      onLogin: onLogin,
                      onRetry: () => unawaited(controller.retry()),
                      onOpenOfficial: () => _openOfficial(context, ''),
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 12),
                sliver: SliverLayoutBuilder(
                  builder: (context, constraints) {
                    final w = constraints.crossAxisExtent;
                    final cross = w >= 1080 ? 3 : (w >= 680 ? 2 : 1);
                    Widget buildCard(BuildContext context, int index) {
                      final lecture = state.records[index];
                      return ActivityCardLayout(
                        key: ValueKey('career-card-${lecture.id}'),
                        posterUrl: lecture.posterUrl,
                        title: lecture.title,
                        auxiliary: lecture.periodLabel,
                        timeRange: activityDateRangeText(
                          lecture.startTime,
                          lecture.endTime,
                        ),
                        location: lecture.location,
                        onTap: () => _openDetail(context, lecture),
                        footer: FilledButton(
                          onPressed: () => _openDetail(context, lecture),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          child: const Text(
                            '查看详情',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.normal),
                          ),
                        ),
                      );
                    }

                    if (cross <= 1) {
                      return SliverList.builder(
                        itemCount: state.records.length,
                        itemBuilder: (context, index) => Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: buildCard(context, index),
                        ),
                      );
                    }

                    return SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cross,
                        mainAxisSpacing: 12,
                        crossAxisSpacing: 12,
                        mainAxisExtent: 236.0,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        buildCard,
                        childCount: state.records.length,
                      ),
                    );
                  },
                ),
              ),
              if (state.hasMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    child: Center(
                      child: state.loadingMore
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : TextButton(
                              key: const ValueKey('career-load-more'),
                              onPressed: state.loading || state.refreshing
                                  ? null
                                  : () => unawaited(controller.loadMore()),
                              child: const Text('加载更多'),
                            ),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 12)),
            ],
          ),
        );
      },
    );
  }

  void _openDetail(BuildContext context, CareerLecture lecture) {
    final handler = onOpenDetail;
    if (handler != null) {
      handler(lecture);
      return;
    }
    unawaited(
      Navigator.of(context, rootNavigator: isCompactLayout(context)).push(
        MaterialPageRoute<void>(
          builder: (_) => CareerLectureDetailPage(
            lecture: lecture,
            controller: controller,
            onOpenOfficial: onOpenOfficial,
          ),
        ),
      ),
    );
  }

  Future<void> _openOfficial(BuildContext context, String id) async {
    final handler = onOpenOfficial;
    if (handler != null) {
      handler(id);
      return;
    }
    final ok = await launchCareerLectureOfficial(id);
    if (!context.mounted || ok) return;
    ToastHost().show('无法打开浏览器，请手动访问 ${careerLectureOfficialUri(id)}');
  }
}

class _CareerFailureState extends StatelessWidget {
  const _CareerFailureState({
    super.key,
    required this.onRetry,
    required this.onLogin,
    required this.onOpenOfficial,
  });
  final VoidCallback onRetry;
  final VoidCallback? onLogin;
  final VoidCallback onOpenOfficial;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '由于职业平台没有接入数智化改革新统一身份验证平台，您必须在校园网下才可以访问相关信息或重试登录。',
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(height: 1.5),
              ),
              TextButton(
                key: const ValueKey('career-open-official'),
                onPressed: onOpenOfficial,
                child: const Text(careerLoginUrl, textAlign: TextAlign.center),
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                children: [
                  OutlinedButton(
                    key: const ValueKey('career-retry'),
                    onPressed: onRetry,
                    child: const Text('重试'),
                  ),
                  FilledButton(
                    onPressed: onLogin ?? onOpenOfficial,
                    child: const Text('登录'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CareerEmptyState extends StatelessWidget {
  const _CareerEmptyState({required this.keyword, required this.onClearSearch});
  final String keyword;
  final VoidCallback onClearSearch;

  @override
  Widget build(BuildContext context) {
    final searching = keyword.trim().isNotEmpty;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.school_outlined,
              size: 44,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              searching ? '没有找到相关的职业规划讲座' : '暂无职业规划讲座',
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.normal),
            ),
            if (searching) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: onClearSearch,
                icon: const Icon(Icons.clear_rounded, size: 18),
                label: const Text('清空搜索'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 先展示列表已有信息，再匿名请求详情。不可读时不阻塞用户前往官网。
class CareerLectureDetailPage extends StatefulWidget {
  const CareerLectureDetailPage({
    super.key,
    required this.lecture,
    required this.controller,
    this.onOpenOfficial,
  });
  final CareerLecture lecture;
  final CareerLectureController controller;
  final ValueChanged<String>? onOpenOfficial;

  @override
  State<CareerLectureDetailPage> createState() =>
      _CareerLectureDetailPageState();
}

class _CareerLectureDetailPageState extends State<CareerLectureDetailPage> {
  CareerLecture? _detail;
  bool _loading = true;
  bool _unavailable = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant CareerLectureDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lecture.id != widget.lecture.id) {
      _detail = null;
      _loading = true;
      _unavailable = false;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    try {
      final result = await widget.controller.loadDetail(widget.lecture);
      if (!mounted || generation != _generation) return;
      setState(() {
        _detail = result;
        _loading = false;
        _unavailable = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _unavailable = true;
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  Future<void> _openOfficial(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text(
          '需要下一步操作',
          style: TextStyle(fontWeight: FontWeight.normal),
        ),
        content: const Text(
          '由于职业平台没有接入数智化改革新统一身份验证平台，请您点击下面的“确定”跳转到浏览器，自行登录报名。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final handler = widget.onOpenOfficial;
    if (handler != null) {
      handler(id);
      return;
    }
    final ok = await launchCareerLectureOfficial(id);
    if (!mounted || ok) return;
    ToastHost().show('无法打开浏览器，请手动访问 ${careerLectureOfficialUri(id)}');
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.controller.service;
    return AnimatedBuilder(
      animation: widget.controller.listenable,
      builder: (context, _) {
        CareerLecture listed = widget.lecture;
        for (final row in widget.controller.current.records) {
          if (row.id == widget.lecture.id) {
            listed = row;
            break;
          }
        }
        final fetched = _detail;
        final lecture = fetched == null ? listed : fetched.withFallback(listed);
        final enrollText = activityDateRangeText(
          lecture.enrollStartTime,
          lecture.enrollEndTime,
        );
        final textTheme = Theme.of(context).textTheme;
        final metadata = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              lecture.title,
              style: textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w500,
                height: 1.27,
              ),
            ),
            if (lecture.typeName.isNotEmpty) ...[
              const SizedBox(height: 8),
              ActivityStatusChip(
                label: lecture.typeName,
                color: Theme.of(context).colorScheme.primary,
              ),
            ],
            const SizedBox(height: 6),
            ActivityDetailInfoRow(
              icon: Icons.schedule_rounded,
              text: activityDateRangeText(lecture.startTime, lecture.endTime),
            ),
            ActivityDetailInfoRow(
              icon: Icons.place_outlined,
              text: lecture.location,
            ),
            ActivityDetailInfoRow(
              icon: Icons.hourglass_bottom_rounded,
              text: lecture.periodLabel,
            ),
            ActivityDetailInfoRow(
              icon: Icons.event_available_outlined,
              text: enrollText.isEmpty ? '' : '报名时间 $enrollText',
            ),
            if (_loading)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  key: const ValueKey('career-detail-loading'),
                  children: [
                    const SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '正在加载详情…',
                      style: textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            if (_unavailable)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  '详情暂时无法加载',
                  key: const ValueKey('career-detail-unavailable'),
                  style: textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: SizedBox(
                width: double.infinity,
                height: 44,
                child: FilledButton.icon(
                  key: const ValueKey('career-detail-open-official'),
                  onPressed: () => unawaited(_openOfficial(lecture.id)),
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('报名'),
                ),
              ),
            ),
          ],
        );
        return ActivityPosterCacheScope(
          lookup: service.peekPoster,
          fetch: service.fetchPoster,
          child: Scaffold(
            appBar: const SecondaryAppBar(title: '讲座详情'),
            extendBodyBehindAppBar: false,
            body: Builder(
              builder: (bodyContext) => SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  24,
                  MediaQuery.paddingOf(bodyContext).top + 12,
                  24,
                  24,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1000),
                    child: ActivityDetailLayout(
                      key: const ValueKey('career-detail-layout'),
                      posterUrl: lecture.posterUrl,
                      showPosterPlaceholder: true,
                      metadata: metadata,
                      abstractText: stripActivityHtml(
                        lecture.briefIntroduction,
                      ).trim(),
                      descriptionText: stripActivityHtml(
                        lecture.description,
                      ).trim(),
                      lookupPoster: service.peekPoster,
                      fetchPoster: service.fetchPoster,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
