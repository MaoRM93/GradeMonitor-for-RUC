import 'dart:async';
import '../auth/v_reauth_dialog.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../backend/service/activities/activity_parser.dart';
import '../../backend/service/activities/activity_time.dart';
import '../../backend/service/career_lectures/career_lecture_models.dart';
import '../../backend/service/career_lectures/career_lecture_service.dart';
import '../../backend/service/career_practice/career_practice_models.dart';
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/career_practice_provider.dart';
import '../../widgets/secondary_app_bar.dart';
import '../../widgets/toast_host.dart';
import '../activities/activity_common_widgets.dart';
import '../activities/activity_detail_layout.dart';

/// 职业实践活动的原生报名页。
///
/// 只处理本页的详情、报名与退报，不读取也不改写成绩、排名、课表状态；
/// 授权失效只在这里提示重新授权。
class CareerPracticeDetailPage extends ConsumerStatefulWidget {
  const CareerPracticeDetailPage({
    super.key,
    required this.activityId,
    this.fallbackLecture,
    this.fallbackTitle = '',
    this.fallbackPosterUrl = '',
    required this.service,
    this.onOpenOfficial,
  });

  final String activityId;

  /// 列表里已有的完整活动信息；详情尚未返回或暂时不可读时先行展示。
  final CareerLecture? fallbackLecture;

  /// 列表里已有的标题与海报；详情还没回来时先占位，避免空白。
  final String fallbackTitle;
  final String fallbackPosterUrl;

  /// 海报字节缓存由列表所属的服务持有，详情页只读复用。
  final CareerLectureService service;
  final ValueChanged<String>? onOpenOfficial;

  @override
  ConsumerState<CareerPracticeDetailPage> createState() =>
      _CareerPracticeDetailPageState();
}

class _CareerPracticeDetailPageState
    extends ConsumerState<CareerPracticeDetailPage> {
  /// 表单输入框按 `question` 缓存，刷新详情时不丢用户已填内容。
  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  final Map<String, String?> _errors = <String, String?>{};

  /// 报名或退报成功后置位，返回列表时据此刷新条目。
  bool _changed = false;

  CareerPracticeDetailController get _controller =>
      ref.read(careerPracticeDetailProvider(widget.activityId).notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_controller.load());
    });
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  TextEditingController _controllerFor(CareerFormField field) {
    final existing = _controllers[field.question];
    if (existing != null) return existing;
    final value = field.value;
    final text = value == null
        ? ''
        : (value is num ? _trimNumber(value) : value.toString());
    final created = TextEditingController(text: text);
    _controllers[field.question] = created;
    return created;
  }

  static String _trimNumber(num value) {
    if (value is int) return value.toString();
    final asDouble = value.toDouble();
    if (asDouble == asDouble.roundToDouble()) {
      return asDouble.toInt().toString();
    }
    return asDouble.toString();
  }

  @override
  Widget build(BuildContext context) {
    final provider = careerPracticeDetailProvider(widget.activityId);
    final state = ref.watch(provider);
    ref.listen(provider, (previous, next) {
      final message = next.message;
      if (message != null && message != previous?.message) {
        ToastHost().show(message);
      }
    });
    final service = widget.service;
    final data = state.data;
    return ActivityPosterCacheScope(
      lookup: service.peekPoster,
      fetch: service.fetchPoster,
      revision: data?.detail.id,
      child: Scaffold(
        appBar: const SecondaryAppBar(title: '活动详情'),
        extendBodyBehindAppBar: false,
        body: PopScope<bool>(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            Navigator.of(context).pop(_changed);
          },
          child: _buildBody(context, state, data),
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    CareerPracticeDetailState state,
    CareerPracticeDetailData? data,
  ) {
    if (data == null) {
      final fallback = widget.fallbackLecture;
      if (fallback != null && widget.service.readToken == null) {
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            24,
            MediaQuery.paddingOf(context).top + 12,
            24,
            32,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ActivityDetailLayout(
                    key: const ValueKey('career-practice-detail-layout'),
                    posterUrl: fallback.posterUrl.trim().isNotEmpty
                        ? fallback.posterUrl.trim()
                        : widget.fallbackPosterUrl,
                    showPosterPlaceholder: true,
                    metadata: _buildFallbackHeader(context, fallback),
                    abstractText: stripActivityHtml(
                      fallback.briefIntroduction,
                    ).trim(),
                    descriptionText: stripActivityHtml(
                      fallback.description,
                    ).trim(),
                    lookupPoster: widget.service.peekPoster,
                    fetchPoster: widget.service.fetchPoster,
                  ),
                  const SizedBox(height: AppShape.gapSection),
                  _buildFallbackEnrollSection(context, state),
                ],
              ),
            ),
          ),
        );
      }
      // 无列表占位且首帧还没发请求时按加载中处理，避免闪一下失败视图。
      if (state.issue == null) {
        return const Center(
          child: CircularProgressIndicator(
            key: ValueKey('career-practice-detail-loading'),
          ),
        );
      }
      return _CareerPracticeFailureView(
        issue: state.issue,
        busy: state.busy,
        onRetry: () => unawaited(_controller.load()),
        onReauthorize: _reauthorize,
        onOpenOfficial: _openOfficial,
      );
    }
    final detail = data.detail;
    final title = detail.title.trim().isNotEmpty
        ? detail.title.trim()
        : widget.fallbackTitle.trim();
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + 12,
        24,
        32,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ActivityDetailLayout(
                key: const ValueKey('career-practice-detail-layout'),
                posterUrl: detail.coverImage.trim().isNotEmpty
                    ? detail.coverImage.trim()
                    : widget.fallbackPosterUrl,
                showPosterPlaceholder: true,
                metadata: _buildHeader(context, data, title),
                abstractText: stripActivityHtml(detail.briefIntroduction)
                    .trim(),
                descriptionText: stripActivityHtml(detail.description)
                    .trim(),
                lookupPoster: widget.service.peekPoster,
                fetchPoster: widget.service.fetchPoster,
              ),
              const SizedBox(height: AppShape.gapSection),
              _buildEnrollSection(context, state, data),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    CareerPracticeDetailData data,
    String title,
  ) {
    final detail = data.detail;
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final typeName = detail.typeName.trim();
    final period = detail.period.trim();
    final quota = detail.enrollQuantity;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title.isEmpty ? '职业实践活动' : title,
          style: textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w500,
            height: 1.27,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (typeName.isNotEmpty)
              ActivityStatusChip(label: typeName, color: scheme.primary),
            ActivityStatusChip(
              label: _stateLabel(data.enrollState),
              color: _stateColor(scheme, data.enrollState),
            ),
            if (detail.hasEnrollAudit)
              ActivityStatusChip(
                label: '需审核',
                color: scheme.onSurfaceVariant,
              ),
          ],
        ),
        const SizedBox(height: 6),
        ActivityDetailInfoRow(
          icon: Icons.schedule_rounded,
          text: activityDateRangeText(
            parseActivityTime(detail.startTime),
            parseActivityTime(detail.endTime),
          ),
        ),
        ActivityDetailInfoRow(
          icon: Icons.place_outlined,
          text: detail.location.trim(),
        ),
        ActivityDetailInfoRow(
          icon: Icons.hourglass_empty_rounded,
          text: period.isEmpty ? '' : '$period 学时',
        ),
        ActivityDetailInfoRow(
          icon: Icons.event_available_outlined,
          text: _enrollWindowText(detail),
        ),
        ActivityDetailInfoRow(
          icon: Icons.groups_outlined,
          text: quota == null ? '' : '限 $quota 人',
        ),
      ],
    );
  }

  String _enrollWindowText(CareerActivityDetail detail) {
    final text = activityDateRangeText(
      parseActivityTime(detail.enrollStartTime),
      parseActivityTime(detail.enrollEndTime),
    );
    return text.isEmpty ? '' : '报名时间 $text';
  }

  Widget _buildFallbackHeader(BuildContext context, CareerLecture lecture) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final title = lecture.title.trim().isNotEmpty
        ? lecture.title.trim()
        : widget.fallbackTitle.trim();
    final enrollText = activityDateRangeText(
      lecture.enrollStartTime,
      lecture.enrollEndTime,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title.isEmpty ? '职业实践活动' : title,
          style: textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w500,
            height: 1.27,
          ),
        ),
        if (lecture.typeName.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          ActivityStatusChip(
            label: lecture.typeName.trim(),
            color: scheme.primary,
          ),
        ],
        const SizedBox(height: 6),
        ActivityDetailInfoRow(
          icon: Icons.schedule_rounded,
          text: activityDateRangeText(lecture.startTime, lecture.endTime),
        ),
        ActivityDetailInfoRow(
          icon: Icons.place_outlined,
          text: lecture.location.trim(),
        ),
        ActivityDetailInfoRow(
          icon: Icons.hourglass_empty_rounded,
          text: lecture.periodLabel,
        ),
        ActivityDetailInfoRow(
          icon: Icons.event_available_outlined,
          text: enrollText.isEmpty ? '' : '报名时间 $enrollText',
        ),
      ],
    );
  }

  Widget _buildFallbackEnrollSection(
    BuildContext context,
    CareerPracticeDetailState state,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final issue = state.issue;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppShape.groupFill(scheme),
        borderRadius: AppShape.outer,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '报名',
            style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 12),
          if (issue == null)
            Row(
              key: const ValueKey('career-practice-detail-loading'),
              children: [
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Text(
                  '正在读取报名状态…',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            )
          else
            _CareerPracticeIssueCard(
              issue: issue,
              busy: state.busy,
              onRetry: () => unawaited(_controller.load()),
              onReauthorize: _reauthorize,
            ),
          const SizedBox(height: 12),
          _buildOfficialFallbackButton(context),
        ],
      ),
    );
  }

  Widget _buildOfficialFallbackButton(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const ValueKey('career-practice-open-official-fallback'),
        onPressed: _openOfficial,
        icon: Icon(
          Icons.open_in_new_rounded,
          size: 16,
          color: scheme.onSurfaceVariant,
        ),
        label: Text(
          '前往官网',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          minimumSize: const Size(0, 36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }

  Widget _buildEnrollSection(
    BuildContext context,
    CareerPracticeDetailState state,
    CareerPracticeDetailData data,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final issue = state.issue;
    final showUnsupportedOfficialButton =
        data.enrollState == CareerEnrollState.notEnrolled &&
        data.windowLabel.isEmpty &&
        data.hasUnsupportedField;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppShape.groupFill(scheme),
        borderRadius: AppShape.outer,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '报名',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (state.refreshing)
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          if (issue != null) ...[
            const SizedBox(height: 12),
            _CareerPracticeIssueCard(
              issue: issue,
              busy: state.busy,
              onRetry: () => unawaited(_controller.load()),
              onReauthorize: _reauthorize,
            ),
          ],
          const SizedBox(height: 12),
          ..._buildEnrollContent(context, state, data),
          if (!showUnsupportedOfficialButton) ...[
            const SizedBox(height: 8),
            _buildOfficialFallbackButton(context),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildEnrollContent(
    BuildContext context,
    CareerPracticeDetailState state,
    CareerPracticeDetailData data,
  ) {
    final scheme = Theme.of(context).colorScheme;
    switch (data.enrollState) {
      case CareerEnrollState.passed:
        return [
          _HintRow(
            icon: Icons.check_circle_outline_rounded,
            color: scheme.primary,
            text: '已报名',
          ),
          const SizedBox(height: 12),
          _ActionButton(
            key: const ValueKey('career-practice-remove-button'),
            label: state.removing ? '取消中…' : '取消报名',
            loading: state.removing,
            onPressed: state.busy ? null : _confirmRemove,
            filled: false,
          ),
        ];
      case CareerEnrollState.pendingAudit:
        return [
          _HintRow(
            icon: Icons.hourglass_top_rounded,
            color: scheme.onSurfaceVariant,
            text: '已提交，等待审核',
          ),
        ];
      case CareerEnrollState.submitted:
        return [
          _HintRow(
            icon: Icons.mark_email_read_outlined,
            color: scheme.onSurfaceVariant,
            text: '已提交',
          ),
        ];
      case CareerEnrollState.rejected:
        final info = data.detail.enroll;
        final reason = info?.rejectReason.trim() ?? '';
        final time = info?.rejectTime.trim() ?? '';
        return [
          _HintRow(
            icon: Icons.error_outline_rounded,
            color: scheme.error,
            text: '审核未通过',
          ),
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 8),
            _DetailLine(label: '原因', text: reason),
          ],
          if (time.isNotEmpty) ...[
            const SizedBox(height: 4),
            _DetailLine(label: '时间', text: time),
          ],
        ];
      case CareerEnrollState.unknown:
        return [
          _HintRow(
            icon: Icons.help_outline_rounded,
            color: scheme.onSurfaceVariant,
            text: '报名状态待确认',
          ),
          const SizedBox(height: 12),
          _ActionButton(
            key: const ValueKey('career-practice-refresh'),
            label: '刷新状态',
            loading: state.refreshing,
            onPressed: state.busy ? null : () => unawaited(_controller.load()),
            filled: false,
          ),
        ];
      case CareerEnrollState.notEnrolled:
        final windowLabel = data.windowLabel;
        if (windowLabel.isNotEmpty) {
          return [
            _HintRow(
              icon: Icons.lock_clock_rounded,
              color: scheme.onSurfaceVariant,
              text: windowLabel,
            ),
            const SizedBox(height: 12),
            _ActionButton(
              key: const ValueKey('career-practice-enroll-button'),
              label: windowLabel,
              loading: false,
              onPressed: null,
              filled: true,
            ),
          ];
        }
        return _buildEnrollForm(context, state, data);
    }
  }

  List<Widget> _buildEnrollForm(
    BuildContext context,
    CareerPracticeDetailState state,
    CareerPracticeDetailData data,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final fields = data.detail.form;
    final hasUnsupported = data.hasUnsupportedField;
    return [
      if (hasUnsupported) ...[
        Container(
          key: const ValueKey('career-practice-unsupported-card'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: scheme.errorContainer.withValues(alpha: .45),
            borderRadius: AppShape.inner,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.report_gmailerrorred_rounded,
                    size: 18,
                    color: scheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '该活动包含当前版本暂不支持的报名项',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: scheme.error,
                        fontWeight: FontWeight.w500,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '为避免提交错误信息，请前往官方平台办理报名。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 40,
                child: FilledButton.icon(
                  key: const ValueKey('career-practice-open-official'),
                  onPressed: _openOfficial,
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('前往官方平台办理'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
      ],
      if (fields.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            '该活动无需填写额外信息，确认后即可报名。',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        )
      else
        for (final field in fields)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _buildField(context, field),
          ),
      const SizedBox(height: 4),
      _ActionButton(
        key: const ValueKey('career-practice-enroll-button'),
        label: state.submitting ? '提交中…' : '立即报名',
        loading: state.submitting,
        onPressed: state.busy || hasUnsupported ? null : _confirmEnroll,
        filled: true,
      ),
    ];
  }

  Widget _buildField(BuildContext context, CareerFormField field) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final explain = field.explain.trim();
    if (field.isExplain) {
      if (explain.isEmpty) return const SizedBox.shrink();
      return Text(
        explain,
        style: textTheme.bodySmall?.copyWith(
          height: 1.5,
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    final controller = _controllerFor(field);
    final error = _errors[field.question];
    final showError = error != null && error.isNotEmpty;
    final label = field.required ? '${field.label} *' : field.label;
    final helper = explain.isNotEmpty
        ? explain
        : (field.error.trim().isNotEmpty ? field.error.trim() : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w500,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          key: ValueKey('career-practice-field-${field.question}'),
          controller: controller,
          enabled: !field.isExplain,
          keyboardType: field.isNumericField
              ? const TextInputType.numberWithOptions(decimal: true)
              : (field.type.trim().toLowerCase() == 'textarea'
                    ? TextInputType.multiline
                    : TextInputType.text),
          textInputAction: field.type.trim().toLowerCase() == 'textarea'
              ? TextInputAction.newline
              : TextInputAction.next,
          maxLines: field.type.trim().toLowerCase() == 'textarea' ? 4 : 1,
          minLines: 1,
          inputFormatters: field.isNumericField
              ? <TextInputFormatter>[
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ]
              : null,
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: AppShape.insetFill(scheme),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 12,
            ),
            border: const OutlineInputBorder(
              borderRadius: AppShape.inner,
              borderSide: BorderSide.none,
            ),
            enabledBorder: const OutlineInputBorder(
              borderRadius: AppShape.inner,
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: AppShape.inner,
              borderSide: BorderSide(color: scheme.primary, width: 1.4),
            ),
            hintText: field.isNumericField ? '请输入数字' : '请输入',
            hintStyle: textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant.withValues(alpha: .7),
            ),
          ),
          style: textTheme.bodyMedium,
          onChanged: (_) {
            if (_errors[field.question] != null) {
              setState(() => _errors[field.question] = null);
            }
          },
        ),
        if (helper != null) ...[
          const SizedBox(height: 4),
          Text(
            helper,
            style: textTheme.bodySmall?.copyWith(
              height: 1.4,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (showError) ...[
          const SizedBox(height: 4),
          Text(
            error,
            style: textTheme.bodySmall?.copyWith(
              height: 1.4,
              color: scheme.error,
            ),
          ),
        ],
      ],
    );
  }

  /// 收集表单值并按官网顺序校验；任何一项不通过都不发请求。
  List<CareerFormField>? _collectFields(CareerPracticeDetailData data) {
    final filled = <CareerFormField>[];
    final errors = <String, String?>{};
    for (final field in data.detail.form) {
      if (field.isExplain) continue;
      final text = _controllerFor(field).text.trim();
      final dynamic value;
      if (field.isNumericField) {
        value = text.isEmpty ? null : num.tryParse(text);
      } else {
        value = text.isEmpty ? null : text;
      }
      final next = field.copyWithValue(value);
      final error = next.validate();
      errors[field.question] = error;
      filled.add(next);
    }
    setState(() {
      _errors
        ..clear()
        ..addAll(errors);
    });
    if (errors.values.any((message) => message != null)) return null;
    return filled;
  }

  Future<void> _confirmEnroll() async {
    final state = ref.read(careerPracticeDetailProvider(widget.activityId));
    final data = state.data;
    if (data == null || state.busy) return;
    final fields = _collectFields(data);
    if (fields == null) {
      ToastHost().show('请先补充必填信息');
      return;
    }
    final summary = <String>[
      for (final field in fields)
        if (field.value != null && field.value.toString().trim().isNotEmpty)
          '${field.label}：${field.value}',
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认报名'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                data.detail.title.trim().isEmpty
                    ? '职业实践活动'
                    : data.detail.title.trim(),
                style: Theme.of(dialogContext).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  height: 1.4,
                ),
              ),
              if (summary.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final line in summary)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      line,
                      style: Theme.of(dialogContext).textTheme.bodySmall
                          ?.copyWith(height: 1.5),
                    ),
                  ),
              ],
              const SizedBox(height: 10),
              Text(
                '提交后由职业发展平台审核，请确认信息无误。',
                style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                  height: 1.5,
                  color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认提交'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final ok = await _controller.submit(fields);
    if (!mounted) return;
    if (ok) {
      _changed = true;
    } else {
      final issue = ref.read(careerPracticeDetailProvider(widget.activityId)).issue;
      if (issue != null) ToastHost().show(issue.message);
    }
  }

  Future<void> _confirmRemove() async {
    final state = ref.read(careerPracticeDetailProvider(widget.activityId));
    if (state.busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('取消报名'),
        content: const Text('取消报名后需要重新报名并再次等待审核，确定要取消吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('再想想'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('取消报名'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final ok = await _controller.removeEnroll();
    if (!mounted) return;
    if (ok) {
      _changed = true;
    } else {
      final issue = ref.read(careerPracticeDetailProvider(widget.activityId)).issue;
      if (issue != null) ToastHost().show(issue.message);
    }
  }

  Future<void> _reauthorize() async {
    if (await showVReauthDialog(context, ref) && mounted) {
      await _controller.load();
    }
  }

  Future<void> _openOfficial() async {
    final handler = widget.onOpenOfficial;
    if (handler != null) {
      handler(widget.activityId);
      return;
    }
    final target = careerLectureOfficialUri(widget.activityId).toString();
    final ok = await openExternalUrl(target);
    if (!mounted || ok) return;
    ToastHost().show('无法打开浏览器，请手动访问 $target');
  }

  static String _stateLabel(CareerEnrollState state) {
    switch (state) {
      case CareerEnrollState.notEnrolled:
        return '未报名';
      case CareerEnrollState.submitted:
        return '已提交';
      case CareerEnrollState.pendingAudit:
        return '待审核';
      case CareerEnrollState.passed:
        return '已报名';
      case CareerEnrollState.rejected:
        return '审核未通过';
      case CareerEnrollState.unknown:
        return '状态待确认';
    }
  }

  static Color _stateColor(ColorScheme scheme, CareerEnrollState state) {
    switch (state) {
      case CareerEnrollState.passed:
        return scheme.primary;
      case CareerEnrollState.rejected:
        return scheme.error;
      case CareerEnrollState.pendingAudit:
      case CareerEnrollState.submitted:
      case CareerEnrollState.unknown:
      case CareerEnrollState.notEnrolled:
        return scheme.onSurfaceVariant;
    }
  }
}

/// 详情完全不可用时整页展示的失败视图。
class _CareerPracticeFailureView extends StatelessWidget {
  const _CareerPracticeFailureView({
    required this.issue,
    required this.busy,
    required this.onRetry,
    required this.onReauthorize,
    required this.onOpenOfficial,
  });

  final CareerPracticeIssue? issue;
  final bool busy;
  final VoidCallback onRetry;
  final Future<void> Function() onReauthorize;
  final VoidCallback onOpenOfficial;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          MediaQuery.paddingOf(context).top + 20,
          20,
          20,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (issue != null)
                _CareerPracticeIssueCard(
                  issue: issue!,
                  busy: busy,
                  onRetry: onRetry,
                  onReauthorize: onReauthorize,
                )
              else
                OutlinedButton(
                  key: const ValueKey('career-practice-detail-retry'),
                  onPressed: onRetry,
                  child: const Text('重试'),
                ),
              const SizedBox(height: 12),
              TextButton.icon(
                key: const ValueKey('career-practice-open-official-fallback'),
                onPressed: onOpenOfficial,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('前往官网'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 失败提示卡片：授权失效时给“重新授权”，其它错误给可重试入口。
class _CareerPracticeIssueCard extends StatelessWidget {
  const _CareerPracticeIssueCard({
    required this.issue,
    required this.busy,
    required this.onRetry,
    required this.onReauthorize,
  });

  final CareerPracticeIssue issue;
  final bool busy;
  final VoidCallback onRetry;
  final Future<void> Function() onReauthorize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final auth = issue.isAuth;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: auth
            ? scheme.errorContainer.withValues(alpha: .4)
            : AppShape.insetFill(scheme),
        borderRadius: AppShape.inner,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  auth
                      ? Icons.lock_outline_rounded
                      : Icons.cloud_off_rounded,
                  size: 18,
                  color: auth ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  auth ? '职业发展平台授权已失效' : issue.message,
                  style: textTheme.bodyMedium?.copyWith(
                    height: 1.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          if (auth) ...[
            const SizedBox(height: 6),
            Text(
              '可先尝试用当前微账号会话静默恢复授权；若仍失败，请到“设置 → 校园账号”重新验证微账号。',
              style: textTheme.bodySmall?.copyWith(
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (auth)
                FilledButton(
                  key: const ValueKey('career-practice-reauthorize'),
                  onPressed: busy ? null : () => unawaited(onReauthorize()),
                  child: const Text('重新授权'),
                ),
              OutlinedButton(
                key: const ValueKey('career-practice-detail-retry'),
                onPressed: busy ? null : onRetry,
                child: Text(auth ? '刷新状态' : '重试'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HintRow extends StatelessWidget {
  const _HintRow({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              height: 1.5,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _DetailLine extends StatelessWidget {
  const _DetailLine({required this.label, required this.text});

  final String label;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      height: 1.5,
      color: scheme.onSurfaceVariant,
    );
    return Text('$label：$text', style: style);
  }
}

/// 统一的行动按钮：loading 时禁用并显示进度，避免重复提交。
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    super.key,
    required this.label,
    required this.loading,
    required this.onPressed,
    required this.filled,
  });

  final String label;
  final bool loading;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final child = loading
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Text(label),
            ],
          )
        : Text(label);
    return SizedBox(
      width: double.infinity,
      height: 44,
      child: filled
          ? FilledButton(onPressed: loading ? null : onPressed, child: child)
          : OutlinedButton(
              onPressed: loading ? null : onPressed,
              child: child,
            ),
    );
  }
}
