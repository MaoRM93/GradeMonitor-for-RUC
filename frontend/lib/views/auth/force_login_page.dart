import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../providers/unified_auth_provider.dart';

import 'unified_login_card.dart';
import 'career_choice.dart';

/// 148 版本起的一次性强制重新登录页（用于增量更新后的老用户）。
///
/// 先选择是否启用职业讲座，再展示数智登录
/// 或双平台登录流程；不允许在未完成数智登录前跳过或返回。
/// 用户的成绩、排名、课表与常规设置均保留在本地，登录后自动恢复。
class ForceLoginPage extends StatefulWidget {
  const ForceLoginPage({super.key, required this.onCompleted});

  /// 完成数智登录后回调。
  final VoidCallback onCompleted;

  @override
  State<ForceLoginPage> createState() => _ForceLoginPageState();
}

class _ForceLoginPageState extends State<ForceLoginPage> {
  bool _career = false;
  bool _chosen = false;
  void _handleSuccess(UnifiedLoginOutcome outcome, bool allOk) {
    if (outcome.canContinue) {
      widget.onCompleted();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: scheme.surfaceContainerLowest,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!_chosen) ...[
                      CareerChoice(
                        value: _career,
                        onChanged: (v) => setState(() => _career = v),
                      ),
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: () => setState(() => _chosen = true),
                        child: const Text('下一步'),
                      ),
                    ] else ...[
                      TextButton(
                        onPressed: () => setState(() => _chosen = false),
                        child: const Text('上一步'),
                      ),
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: AppShape.groupFill(scheme),
                          borderRadius: AppShape.outer,
                        ),
                        child: UnifiedLoginCard(
                          includeCareer: _career,
                          initialAccount: '',
                          compact: true,
                          onSuccess: _handleSuccess,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
