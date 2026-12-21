/// 单项诊断检查详情页。
library;

import 'package:flutter/material.dart';

import '../../../core/diagnostics/diagnostic_models.dart';
import '../../../core/diagnostics/diagnostic_runner.dart';
import '../../../widgets/secondary_app_bar.dart';
import '../../../widgets/settings/settings_components.dart';
import 'log_viewer_page.dart';

class DiagnosticDetailPage extends StatefulWidget {
  const DiagnosticDetailPage({
    super.key,
    required this.item,
    required this.runner,
  });

  final DiagnosticItem item;
  final DiagnosticRunner runner;

  @override
  State<DiagnosticDetailPage> createState() => _DiagnosticDetailPageState();
}

class _DiagnosticDetailPageState extends State<DiagnosticDetailPage> {
  @override
  void initState() {
    super.initState();
    widget.runner.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.runner.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  String _statusLabel(DiagnosticStatus? status) => switch (status) {
    DiagnosticStatus.running => '检查中',
    DiagnosticStatus.passed => '正常',
    DiagnosticStatus.failed => '异常',
    DiagnosticStatus.needsConfig => '需配置',
    DiagnosticStatus.noData => '无数据',
    DiagnosticStatus.skipped => '已跳过',
    DiagnosticStatus.unsupported => '当前设备不支持',
    DiagnosticStatus.cancelled => '已取消',
    _ => '未检查',
  };

  String _fmtTime(DateTime dt) {
    String p2(int n) => n.toString().padLeft(2, '0');
    return '${p2(dt.hour)}:${p2(dt.minute)}:${p2(dt.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.runner.resultOf(widget.item.id);
    final running = widget.runner.isRunning(widget.item.id);
    final cs = Theme.of(context).colorScheme;

    final safe = MediaQuery.paddingOf(context);
    return Scaffold(
      appBar: SecondaryAppBar(title: widget.item.title),
      extendBodyBehindAppBar: false,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, safe.bottom + 24),
        children: [
          SegmentedSettingsGroup(
            children: [
              _DetailRow(
                '检查结果',
                _statusLabel(
                  running ? DiagnosticStatus.running : result?.status,
                ),
              ),
              _DetailRow('检查方式', widget.item.kind.label),
              if (result != null) ...[
                _DetailRow('执行时间', _fmtTime(result.executedAt)),
                _DetailRow('耗时', '${result.durationMs} ms'),
                _DetailRow('摘要', result.summary),
              ],
            ],
          ),
          if (result?.detail != null && result!.detail!.isNotEmpty) ...[
            const SizedBox(height: 14),
            SettingsGroup(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    result.status == DiagnosticStatus.failed ? '失败原因' : '说明',
                    style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    result.detail!,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: result.status == DiagnosticStatus.failed
                          ? cs.error
                          : cs.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (result?.suggestion != null && result!.suggestion!.isNotEmpty) ...[
            const SizedBox(height: 14),
            SettingsGroup(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '处理建议',
                    style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    result.suggestion!,
                    style: TextStyle(fontSize: 13.5, color: cs.onSurface),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: running
                      ? null
                      : () => widget.runner.runOne(widget.item),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(result == null ? '开始测试' : '重新检查'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => LogViewerPage(
                          initialModule: widget.item.moduleFilter,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.article_rounded, size: 18),
                  label: const Text('查看日志'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: TextStyle(fontSize: 13.5, color: cs.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
