import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../backend/auth/unified_auth_service.dart';
import '../../providers/unified_auth_provider.dart';
import 'unified_login_card.dart';

/// 六天周期到期后的统一重新认证页。
class ReauthPage extends ConsumerStatefulWidget {
  const ReauthPage({super.key, required this.onCompleted});

  /// 重新认证成功后回调（关闭本页并恢复后台任务）。
  final VoidCallback onCompleted;

  @override
  ConsumerState<ReauthPage> createState() => _ReauthPageState();
}

class _ReauthPageState extends ConsumerState<ReauthPage> {
  final _record = UnifiedAuthService.instance.loadRecord();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final view = ref.watch(unifiedAuthProvider);
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: AppShape.groupFill(scheme),
                  borderRadius: AppShape.outer,
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: .35),
                  ),
                ),
                child: UnifiedLoginCard(
                  mode: UnifiedLoginCardMode.reauth,
                  initialAccount: _record.account,
                  vSessionActive: view.vSignedIn,
                  compact: true,
                  onSuccess: (outcome, allOk) {
                    if (allOk) {
                      widget.onCompleted();
                    }
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
