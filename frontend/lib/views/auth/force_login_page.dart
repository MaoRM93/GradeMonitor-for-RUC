import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../providers/unified_auth_provider.dart';

import 'unified_login_card.dart';

/// 138 版本起的一次性强制重新登录页（用于增量更新后的老用户）。
///
/// 强制展示完整的账号、数智密码、微密码（可切换一致/独立）
/// 与双平台验证码流程；不允许在未完成数智登录前跳过或返回。
/// 用户的成绩、排名、课表与常规设置均保留在本地，登录后自动恢复。
class ForceLoginPage extends StatefulWidget {
  const ForceLoginPage({super.key, required this.onCompleted});

  /// 完成登录（双平台全部成功）后回调。
  final VoidCallback onCompleted;

  @override
  State<ForceLoginPage> createState() => _ForceLoginPageState();
}

class _ForceLoginPageState extends State<ForceLoginPage> {
  void _handleSuccess(UnifiedLoginOutcome outcome, bool allOk) {
    if (allOk) {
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
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Icon(
                        Icons.warning_rounded,
                        size: 42,
                        color: scheme.error,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '您必须重新完成一次登录',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: scheme.error,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '由于职业规划平台始终没有完成数智化改革任务，为保证您的使用体验，您必须在校园网环境下登录您的数智和微两大平台，两平台账号一致，密码请您根据实际情况勾选是否一致。如密码一致，您只需要输入一次密码和两个验证码后，程序将为您自动登录，您的成绩与进度数据不会丢失。',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.55,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: AppShape.groupFill(scheme),
                        borderRadius: AppShape.outer,
                      ),
                      child: UnifiedLoginCard(
                        mode: UnifiedLoginCardMode.login,
                        initialAccount: '',
                        compact: true,
                        onSuccess: _handleSuccess,
                      ),
                    ),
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
