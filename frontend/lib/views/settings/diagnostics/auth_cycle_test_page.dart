/// 开发者诊断：认证周期时间模拟测试页（纯内存计算，不影响真实认证记录）。
library;

import 'package:flutter/material.dart';

import '../../../backend/auth/auth_auto_refresh.dart';
import '../../../backend/auth/unified_auth_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../widgets/secondary_app_bar.dart';
import '../../../widgets/settings/settings_components.dart';

enum _SimOutcome { success, failure, offline, timeout }

class AuthCycleTestPage extends StatefulWidget {
  const AuthCycleTestPage({super.key});

  @override
  State<AuthCycleTestPage> createState() => _AuthCycleTestPageState();
}

class _AuthCycleTestPageState extends State<AuthCycleTestPage> {
  int _selectedHours = 120;
  _SimOutcome _outcome = _SimOutcome.success;
  String? _resultTitle;
  List<String> _details = const <String>[];
  bool _passed = true;

  void _runSimulation() {
    final base = DateTime.utc(2026, 1, 1);
    final now = base.add(Duration(hours: _selectedHours));
    final initial = UnifiedAuthRecord(
      account: 'demo',
      lastActiveAuthUtc: base,
      lastUserAuthUtc: base,
    );
    final decision = evaluateAutoRefresh(initial, nowUtc: now);

    final notes = <String>['判定结果: ${decision.name}'];
    var ok = true;
    String title;

    if (_selectedHours >= 168) {
      title = '进入原有到期流程';
      ok = decision == AutoRefreshDecision.expired;
      notes.add('已满 168 小时，不再自动刷新，等待用户重新认证。');
    } else if (_outcome == _SimOutcome.success) {
      final reset = initial.copyWith(
        lastActiveAuthUtc: now,
        lastAutoRefreshUtc: now,
        lastAutoRefreshOkUtc: now,
        autoRefreshCycle: null,
      );
      final nextRefresh = AuthPolicy.autoRefreshDueAt(reset.lastActiveAuthUtc!);
      final nextReauth = AuthPolicy.nextReauthAt(reset.lastActiveAuthUtc!);
      title = '已开启新周期';
      notes.add('旧周期提醒取消，不会弹出过期提示。');
      notes.add('下次刷新偏移: ${nextRefresh.difference(now).inHours} 小时');
      notes.add('下次到期偏移: ${nextReauth.difference(now).inHours} 小时');
      ok = decision == AutoRefreshDecision.due;
    } else if (_outcome == _SimOutcome.offline) {
      title = '保留本周期补偿机会';
      notes.add('明确离线且未发出请求，不写入尝试标记。');
      notes.add('网络恢复后仍会在 168 小时前再次检查。');
      ok = decision == AutoRefreshDecision.due;
    } else if (_outcome == _SimOutcome.timeout) {
      final after = initial.copyWith(
        lastAutoRefreshUtc: now,
        autoRefreshCycle: initial.cycleId,
      );
      final retry = evaluateAutoRefresh(
        after,
        nowUtc: now.add(const Duration(minutes: 10)),
      );
      title = '本周期不再重试';
      notes.add('请求结果未知，已记录尝试标记。');
      notes.add('10 分钟后再次判定: ${retry.name}');
      ok = retry == AutoRefreshDecision.alreadyTried;
    } else {
      final after = initial.copyWith(
        lastAutoRefreshUtc: now,
        autoRefreshCycle: initial.cycleId,
      );
      final retry = evaluateAutoRefresh(
        after,
        nowUtc: now.add(const Duration(hours: 1)),
      );
      title = '保持原周期并沿用旧流程';
      if (_selectedHours == 144) {
        notes.add('进入第 6 天第一次提醒。');
      } else if (_selectedHours == 156) {
        notes.add('进入第 6.5 天第二次提醒。');
      } else {
        notes.add('后续按 144 / 156 / 168 小时执行提醒和到期流程。');
      }
      notes.add('再次判定结果: ${retry.name}');
      ok = retry == AutoRefreshDecision.alreadyTried;
    }

    setState(() {
      _resultTitle = title;
      _details = notes;
      _passed = ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const hourOptions = <(int, String)>[
      (120, '第5天'),
      (144, '第6天'),
      (156, '第6.5天'),
      (168, '第7天'),
    ];
    const outcomeOptions = <(_SimOutcome, String)>[
      (_SimOutcome.success, '成功'),
      (_SimOutcome.failure, '失败'),
      (_SimOutcome.offline, '离线'),
      (_SimOutcome.timeout, '超时'),
    ];

    final safe = MediaQuery.paddingOf(context);
    return Scaffold(
      appBar: const SecondaryAppBar(title: '认证周期测试'),
      extendBodyBehindAppBar: false,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, safe.bottom + 24),
        children: [
          SettingsGroup(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '模拟时间',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: [
                      for (final (hours, label) in hourOptions)
                        ButtonSegment<int>(value: hours, label: Text(label)),
                    ],
                    selected: <int>{_selectedHours},
                    onSelectionChanged: (values) {
                      if (values.isNotEmpty) {
                        setState(() => _selectedHours = values.first);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '模拟结果',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<_SimOutcome>(
                    showSelectedIcon: false,
                    segments: [
                      for (final (outcome, label) in outcomeOptions)
                        ButtonSegment<_SimOutcome>(
                          value: outcome,
                          label: Text(label),
                        ),
                    ],
                    selected: <_SimOutcome>{_outcome},
                    onSelectionChanged: (values) {
                      if (values.isNotEmpty) {
                        setState(() => _outcome = values.first);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _runSimulation,
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('开始测试'),
                  ),
                ),
              ],
            ),
          ),
          if (_resultTitle != null) ...[
            const SizedBox(height: 16),
            SettingsGroup(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _passed
                            ? Icons.check_circle_outline_rounded
                            : Icons.error_outline_rounded,
                        color: _passed ? AppTheme.success : AppTheme.error,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _resultTitle!,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: _passed ? AppTheme.success : AppTheme.error,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  for (final line in _details)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        line,
                        style: TextStyle(fontSize: 13.5, color: cs.onSurface),
                      ),
                    ),
                ],
              ),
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
