import 'dart:convert';
import 'career_choice.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/service/nav_signal.dart';
import '../../providers/unified_auth_provider.dart';

Future<bool> showVReauthDialog(
  BuildContext context,
  WidgetRef ref, {
  bool enabling = false,
}) async {
  final view = ref.read(unifiedAuthProvider);
  if (!view.hasAccount) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('账号状态暂不可用，请稍后重试')));
    return false;
  }
  if (view.needsReauth) {
    requestAuthDeepLink(const AuthDeepLinkTarget(route: 'reauth'));
    return false;
  }
  if (enabling) {
    return await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => Scaffold(
              appBar: AppBar(title: const Text('开启职业规划讲座')),
              body: Center(
                child: _VReauthDialog(account: view.account, enabling: true),
              ),
            ),
          ),
        ) ??
        false;
  }
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _VReauthDialog(account: view.account),
      ) ??
      false;
}

class _VReauthDialog extends ConsumerStatefulWidget {
  const _VReauthDialog({required this.account, this.enabling = false});
  final bool enabling;
  final String account;

  @override
  ConsumerState<_VReauthDialog> createState() => _VReauthDialogState();
}

class _VReauthDialogState extends ConsumerState<_VReauthDialog> {
  final password = TextEditingController();
  final code = TextEditingController();
  bool loading = true;
  bool submitting = false;
  bool ready = false;
  bool needsCode = true;
  Uint8List? image;
  String? error;

  @override
  void initState() {
    super.initState();
    _captcha();
  }

  @override
  void dispose() {
    password.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> _captcha([String? message]) async {
    setState(() {
      loading = true;
      ready = false;
      code.clear();
      error = message;
    });
    final result = await ref
        .read(unifiedAuthProvider.notifier)
        .fetchCaptcha('v');
    if (!mounted) return;
    Uint8List? bytes;
    if (result != null && result.required) {
      try {
        bytes = base64Decode(result.image.split(',').last);
      } on FormatException {
        bytes = null;
      }
    }
    setState(() {
      loading = false;
      image = bytes;
      needsCode = result?.required ?? true;
      ready = result != null && (!needsCode || bytes?.isNotEmpty == true);
      if (!ready) error = '无法获取微人大验证码，请连接校园网或校园 VPN 后重试。';
    });
    if (!ready && widget.enabling) {
      await showCareerRollback(context, '无法获取微人大验证码');
      if (mounted) Navigator.pop(context, false);
    }
  }

  Future<void> _submit() async {
    if (loading || submitting || !ready) return;
    if (ref.read(unifiedAuthProvider).account != widget.account) {
      Navigator.pop(context, false);
      return;
    }
    if (password.text.isEmpty || (needsCode && code.text.trim().isEmpty)) {
      setState(() => error = needsCode ? '请输入微密码和验证码' : '请输入微密码');
      return;
    }
    setState(() => submitting = true);
    final (ok, message) = await ref
        .read(unifiedAuthProvider.notifier)
        .reauthPlatform(
          platform: 'v',
          password: password.text,
          captcha: code.text.trim(),
        );
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
      return;
    }
    if (widget.enabling) {
      await showCareerRollback(context, message);
      if (mounted) Navigator.pop(context, false);
      return;
    }
    submitting = false;
    await _captcha(message);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(widget.enabling ? '登录微人大' : '重新登录微人大'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('学号  ${widget.account}'),
            TextField(
              controller: password,
              enabled: !submitting,
              obscureText: true,
              decoration: const InputDecoration(labelText: '微密码'),
              onSubmitted: needsCode ? null : (_) => _submit(),
            ),
            if (loading)
              const LinearProgressIndicator()
            else if (needsCode)
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: code,
                      enabled: !submitting,
                      decoration: const InputDecoration(labelText: '微验证码'),
                      onSubmitted: (_) => _submit(),
                    ),
                  ),
                  TextButton(
                    onPressed: submitting ? null : () => _captcha(),
                    child: image == null
                        ? const Text('重试')
                        : Image.memory(
                            image!,
                            width: 96,
                            height: 42,
                            semanticLabel: '刷新验证码',
                            errorBuilder: (_, _, _) => const Text('刷新验证码'),
                          ),
                  ),
                ],
              ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: submitting ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: !ready || submitting ? null : _submit,
          child: Text(
            submitting
                ? '登录中…'
                : widget.enabling
                ? '登录'
                : '重新登录',
          ),
        ),
      ],
    );
  }
}
