/// 开发者诊断：功能测试页面。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/diagnostics/diagnostic_models.dart';
import '../../../core/diagnostics/diagnostic_registry.dart';
import '../../../core/diagnostics/diagnostic_runner.dart';
import '../../../core/theme/app_theme.dart';
import '../../../widgets/secondary_app_bar.dart';
import '../../../widgets/settings/settings_components.dart';
import '../../../widgets/toast_host.dart';
import 'auth_cycle_test_page.dart';
import 'diagnostic_detail_page.dart';

enum _TestFilter { all, failed, pending }

class FeatureTestPage extends StatefulWidget {
  const FeatureTestPage({super.key});

  @override
  State<FeatureTestPage> createState() => _FeatureTestPageState();
}

class _FeatureTestPageState extends State<FeatureTestPage> {
  late final DiagnosticRunner _runner;
  _TestFilter _filter = _TestFilter.all;

  @override
  void initState() {
    super.initState();
    _runner = DiagnosticRunner(buildDiagnosticItems());
    _runner.addListener(_onChanged);
  }

  @override
  void dispose() {
    _runner.cancel();
    _runner.removeListener(_onChanged);
    _runner.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  (String, Color) _statusMeta(BuildContext context, DiagnosticItem item) {
    final cs = Theme.of(context).colorScheme;
    if (_runner.isRunning(item.id)) return ('检查中', cs.primary);
    final res = _runner.resultOf(item.id);
    if (res == null) return ('未检查', cs.onSurfaceVariant);
    return switch (res.status) {
      DiagnosticStatus.passed => ('正常', AppTheme.success),
      DiagnosticStatus.failed => ('异常', AppTheme.error),
      DiagnosticStatus.needsConfig => ('需配置', Colors.orange),
      DiagnosticStatus.noData => ('无数据', cs.onSurfaceVariant),
      DiagnosticStatus.skipped => ('已跳过', cs.onSurfaceVariant),
      DiagnosticStatus.unsupported => ('不支持', cs.onSurfaceVariant),
      DiagnosticStatus.cancelled => ('已取消', cs.onSurfaceVariant),
      DiagnosticStatus.running => ('检查中', cs.primary),
      DiagnosticStatus.idle => ('未检查', cs.onSurfaceVariant),
    };
  }

  bool _matchesFilter(DiagnosticItem item) {
    final res = _runner.resultOf(item.id);
    return switch (_filter) {
      _TestFilter.all => true,
      _TestFilter.failed => res?.status == DiagnosticStatus.failed,
      _TestFilter.pending => res == null,
    };
  }

  Future<void> _copyReport() async {
    final report = _runner.buildReport();
    await Clipboard.setData(ClipboardData(text: report));
    if (mounted) {
      ToastHost().show('已复制检查报告');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final grouped = <String, List<DiagnosticItem>>{};
    for (final item in _runner.items) {
      if (!_matchesFilter(item)) continue;
      grouped.putIfAbsent(item.category, () => <DiagnosticItem>[]).add(item);
    }

    final safe = MediaQuery.paddingOf(context);
    return Scaffold(
      appBar: SecondaryAppBar(
        title: '功能测试',
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_all_rounded),
            tooltip: '复制报告',
            onPressed: _copyReport,
          ),
        ],
      ),
      extendBodyBehindAppBar: false,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, safe.bottom + 24),
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _runner.batchRunning
                      ? _runner.cancel
                      : () => _runner.runBatch(),
                  icon: Icon(
                    _runner.batchRunning
                        ? Icons.stop_rounded
                        : Icons.play_arrow_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _runner.batchRunning
                        ? '取消 (${_runner.batchDone}/${_runner.batchTotal})'
                        : '全部检查',
                  ),
                ),
              ),
              if (!_runner.batchRunning && _runner.failedCount > 0) ...[
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: () => _runner.runBatch(failedOnly: true),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重跑异常'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          SettingsGroup(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _SummaryCounter('通过', _runner.passedCount, AppTheme.success),
                _SummaryCounter('异常', _runner.failedCount, AppTheme.error),
                _SummaryCounter(
                  '跳过',
                  _runner.skippedCount,
                  cs.onSurfaceVariant,
                ),
                _SummaryCounter(
                  '未检查',
                  _runner.pendingCount,
                  cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              for (final (value, label) in <(_TestFilter, String)>[
                (_TestFilter.all, '全部'),
                (_TestFilter.failed, '异常'),
                (_TestFilter.pending, '未检查'),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _filter == value,
                  onSelected: (_) => setState(() => _filter = value),
                ),
            ],
          ),
          const SizedBox(height: 12),
          SegmentedSettingsGroup(
            children: [
              SettingsCategoryTile(
                icon: Icons.timelapse_rounded,
                iconBg: cs.primaryContainer,
                iconFg: cs.onPrimaryContainer,
                title: '认证周期测试',
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const AuthCycleTestPage(),
                    ),
                  );
                },
              ),
            ],
          ),
          if (grouped.isEmpty) ...[
            const SizedBox(height: 32),
            Center(
              child: Text(
                '当前筛选下没有检查项',
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
            ),
          ],
          for (final entry in grouped.entries) ...[
            const SizedBox(height: AppShape.gapSection),
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Text(
                entry.key,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: cs.primary,
                ),
              ),
            ),
            SegmentedSettingsGroup(
              children: [
                for (final item in entry.value)
                  Builder(
                    builder: (ctx) {
                      final (label, color) = _statusMeta(ctx, item);
                      return InkWell(
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => DiagnosticDetailPage(
                                item: item,
                                runner: _runner,
                              ),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 14,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  item.title,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w500,
                                    color: cs.onSurface,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                label,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: color,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 20,
                                color: cs.onSurfaceVariant.withValues(
                                  alpha: .65,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          Text(
            '测试不会修改现有数据。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _SummaryCounter extends StatelessWidget {
  const _SummaryCounter(this.label, this.count, this.color);

  final String label;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$count',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
