/// 开发者诊断：分页脱敏日志查看器。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/logger/app_logger.dart';
import '../../../core/theme/app_theme.dart';
import '../../../widgets/secondary_app_bar.dart';
import '../../../widgets/settings/settings_components.dart';
import '../../../widgets/toast_host.dart';

class LogViewerPage extends StatefulWidget {
  const LogViewerPage({super.key, this.initialModule});

  final String? initialModule;

  @override
  State<LogViewerPage> createState() => _LogViewerPageState();
}

class _LogViewerPageState extends State<LogViewerPage> {
  static const int _pageSize = 100;

  final TextEditingController _search = TextEditingController();
  final List<LogEntry> _entries = <LogEntry>[];
  LogLevel? _minLevel;
  String? _moduleFilter;
  bool _loading = false;
  bool _hasMore = false;
  bool _verbose = false;

  @override
  void initState() {
    super.initState();
    _moduleFilter = widget.initialModule;
    _verbose = AppLogger.isVerboseEnabled;
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _entries.clear();
    });
    final res = await AppLogger.readRecentEntries(
      limit: _pageSize,
      offset: 0,
      minLevel: _minLevel,
      module: _moduleFilter,
      keyword: _search.text,
    );
    if (!mounted) return;
    setState(() {
      _entries.addAll(res.entries);
      _hasMore = res.hasMore;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    setState(() => _loading = true);
    final res = await AppLogger.readRecentEntries(
      limit: _pageSize,
      offset: _entries.length,
      minLevel: _minLevel,
      module: _moduleFilter,
      keyword: _search.text,
    );
    if (!mounted) return;
    setState(() {
      _entries.addAll(res.entries);
      _hasMore = res.hasMore;
      _loading = false;
    });
  }

  Future<void> _exportLogs() async {
    final content = await AppLogger.exportRedactedLogs(
      minLevel: _minLevel,
      module: _moduleFilter,
      keyword: _search.text,
    );
    await Clipboard.setData(ClipboardData(text: content));
    if (mounted) {
      ToastHost().show(content.isEmpty ? '没有可复制的日志' : '已复制脱敏日志');
    }
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空日志'),
        content: const Text('清空后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await AppLogger.clearLogs();
    await _reload();
  }

  void _toggleVerbose(bool enabled) {
    AppLogger.setVerboseEnabled(enabled);
    setState(() => _verbose = enabled);
  }

  Color _levelColor(BuildContext context, LogLevel level) => switch (level) {
    LogLevel.error => AppTheme.error,
    LogLevel.warning => Colors.orange,
    LogLevel.debug => Theme.of(context).colorScheme.onSurfaceVariant,
    LogLevel.info => Theme.of(context).colorScheme.primary,
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: SecondaryAppBar(
        title: '运行日志',
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_all_rounded),
            tooltip: '导出',
            onPressed: _exportLogs,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: '清空日志',
            onPressed: _confirmClear,
          ),
        ],
      ),
      extendBodyBehindAppBar: false,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              children: [
                TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _reload(),
                  decoration: InputDecoration(
                    hintText: '搜索日志',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                    filled: true,
                    fillColor: AppShape.groupFill(cs),
                    border: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(14)),
                      borderSide: BorderSide.none,
                    ),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: _reload,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (level, label) in <(LogLevel?, String)>[
                        (null, '全部'),
                        (LogLevel.error, '错误'),
                        (LogLevel.warning, '警告'),
                        (LogLevel.info, '信息'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(label),
                            selected: _minLevel == level,
                            onSelected: (_) {
                              setState(() => _minLevel = level);
                              _reload();
                            },
                          ),
                        ),
                      if (_moduleFilter != null && _moduleFilter!.isNotEmpty)
                        InputChip(
                          label: Text(_moduleFilter!),
                          onDeleted: () {
                            setState(() => _moduleFilter = null);
                            _reload();
                          },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedSettingsGroup(
                  children: [
                    SettingsToggleItem(
                      title: '详细日志',
                      subtitle: _verbose ? '记录更多运行信息，30 分钟后自动关闭。' : null,
                      value: _verbose,
                      onChanged: _toggleVerbose,
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading && _entries.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : _entries.isEmpty
                ? Center(
                    child: Text(
                      '暂无日志记录',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    itemCount: _entries.length + (_hasMore ? 1 : 0),
                    itemBuilder: (ctx, index) {
                      if (index == _entries.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: OutlinedButton(
                              onPressed: _loading ? null : _loadMore,
                              child: Text(_loading ? '加载中' : '加载更多'),
                            ),
                          ),
                        );
                      }
                      final e = _entries[index];
                      final shortTime = e.timestamp.length >= 19
                          ? e.timestamp.substring(11, 19)
                          : e.timestamp;
                      return InkWell(
                        onTap: () {
                          showDialog<void>(
                            context: context,
                            builder: (dCtx) => AlertDialog(
                              title: Text(e.module),
                              content: SingleChildScrollView(
                                child: SelectableText(
                                  e.raw,
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(text: e.raw),
                                    );
                                    Navigator.pop(dCtx);
                                    ToastHost().show('已复制');
                                  },
                                  child: const Text('复制'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.pop(dCtx),
                                  child: const Text('关闭'),
                                ),
                              ],
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    shortTime,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    e.module,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: _levelColor(ctx, e.level),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                e.message,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: cs.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
