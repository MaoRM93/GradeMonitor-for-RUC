/// 统一登录卡片。
///
/// 一个入口、一个学号框、一套或两套密码、两套独立验证码、一个登录按钮。
/// 首次启动引导、设置页账号登录、七天周期后的重新认证都复用这一个组件，
/// 保证不存在“不同页面使用不同认证逻辑”的情况。
library;

import 'dart:async';
import 'dart:io';
import 'career_choice.dart';
import '../../core/service/notification_service.dart';
import '../../core/service/platform_info.dart';
import '../../widgets/toast_host.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../backend/auth/unified_auth_service.dart';
import '../../providers/unified_auth_provider.dart';

/// 卡片的两种用法。
enum UnifiedLoginCardMode {
  /// 常规登录：两套密码 + 两套验证码。
  login,

  /// 七天周期到点后的重新认证：仅重新认证数智人大。
  reauth,
}

class UnifiedLoginCard extends ConsumerStatefulWidget {
  const UnifiedLoginCard({
    super.key,
    this.includeCareer = false,
    this.mode = UnifiedLoginCardMode.login,
    this.initialAccount = '',
    this.vSessionActive = false,
    this.compact = false,
    this.onSuccess,
  });

  final bool includeCareer;
  final UnifiedLoginCardMode mode;
  final String initialAccount;

  /// 微人大会话是否仍然有效（重新认证页据此显示“已登录 ✓”）。
  final bool vSessionActive;
  final bool compact;

  /// 数智会话提交后回调；[allOk] 表示两个平台都成功。
  final void Function(UnifiedLoginOutcome outcome, bool allOk)? onSuccess;

  @override
  ConsumerState<UnifiedLoginCard> createState() => _UnifiedLoginCardState();
}

class _UnifiedLoginCardState extends ConsumerState<UnifiedLoginCard> {
  late final TextEditingController _accountCtrl;
  final TextEditingController _passwordCtrl = TextEditingController();
  final TextEditingController _vPasswordCtrl = TextEditingController();
  final TextEditingController _myCaptchaCtrl = TextEditingController();
  final TextEditingController _vCaptchaCtrl = TextEditingController();

  bool _sharedPassword = true;
  bool _hidePassword = true;
  bool _hideVPassword = true;
  bool _submitting = false;

  AuthCaptchaView? _myCaptcha;
  AuthCaptchaView? _vCaptcha;
  bool _myCaptchaLoading = false;
  bool _vCaptchaLoading = false;
  String? _myCaptchaError;
  String? _vCaptchaError;

  UnifiedLoginOutcome? _outcome;
  String? _formError;

  bool get _isReauth => widget.mode == UnifiedLoginCardMode.reauth;

  @override
  void initState() {
    super.initState();
    _accountCtrl = TextEditingController(text: widget.initialAccount);
    if (_isReauth) {
      unawaited(_fillSaved());
      _accountCtrl.addListener(() {
        if (_accountCtrl.text != widget.initialAccount) {
          _passwordCtrl.clear();
          _vPasswordCtrl.clear();
        }
      });
    }
    // 只有明确选择职业讲座才准备微人大会话。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_loadCaptcha('my'));
      if (widget.includeCareer) unawaited(_loadCaptcha('v'));
    });
  }

  @override
  void didUpdateWidget(covariant UnifiedLoginCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_accountCtrl.text.isEmpty && widget.initialAccount.isNotEmpty) {
      _accountCtrl.text = widget.initialAccount;
    }
  }

  @override
  void dispose() {
    _accountCtrl.dispose();
    _passwordCtrl.dispose();
    _vPasswordCtrl.dispose();
    _myCaptchaCtrl.dispose();
    _vCaptchaCtrl.dispose();
    super.dispose();
  }

  /// 只刷新指定平台的验证码，绝不影响另一个平台的验证码会话。
  Future<void> _loadCaptcha(String platform) async {
    final isMy = platform == 'my';
    if (isMy) {
      if (_myCaptchaLoading) return;
      setState(() {
        _myCaptchaLoading = true;
        _myCaptchaError = null;
      });
    } else {
      if (_vCaptchaLoading) return;
      setState(() {
        _vCaptchaLoading = true;
        _vCaptchaError = null;
      });
    }
    final result = await ref
        .read(unifiedAuthProvider.notifier)
        .fetchCaptcha(platform);
    if (!mounted) return;
    setState(() {
      if (isMy) {
        _myCaptchaLoading = false;
        _myCaptcha = result;
        _myCaptchaCtrl.clear();
        _myCaptchaError = result == null ? '验证码加载失败，点击图片重试' : null;
      } else {
        _vCaptchaLoading = false;
        _vCaptcha = result;
        _vCaptchaCtrl.clear();
        _vCaptchaError = result == null ? '验证码加载失败，请您在校园网下重试。' : null;
      }
    });
  }

  /// 切换“两个平台密码一致”时清空不再使用的输入，避免意外提交旧密码。
  void _setSharedPassword(bool value) {
    if (_sharedPassword == value) return;
    setState(() {
      _sharedPassword = value;
      // 切回一致：清掉独立密码，防止把旧值带到共用密码上；
      // 切到独立：微人大密码同样清空，由用户单独输入。
      _vPasswordCtrl.clear();
    });
  }

  Future<void> _fillSaved() async {
    final auth = UnifiedAuthService.instance;
    final record = auth.loadRecord();
    final saved = await auth.loadSavedPasswords();
    if (!mounted ||
        _submitting ||
        _passwordCtrl.text.isNotEmpty ||
        _accountCtrl.text != record.account ||
        auth.loadRecord().account != record.account)
      return;
    setState(() {
      _sharedPassword = !widget.includeCareer || record.passwordsShared;
      _passwordCtrl.text = saved.my;
      if (!_sharedPassword) _vPasswordCtrl.text = saved.v ?? '';
    });
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final account = _accountCtrl.text.trim();
    if (account.isEmpty) {
      setState(() => _formError = '请输入学号');
      return;
    }
    final password = _passwordCtrl.text;
    final vPassword = _sharedPassword ? password : _vPasswordCtrl.text;
    if (password.isEmpty) {
      setState(() => _formError = '请输入数智密码');
      return;
    }
    if (!_sharedPassword && vPassword.isEmpty) {
      setState(() => _formError = '请输入微密码');
      return;
    }

    setState(() {
      _submitting = true;
      _formError = null;
      _outcome = null;
    });

    final controller = ref.read(unifiedAuthProvider.notifier);
    final outcome = await controller.login(
      includeCareer: widget.includeCareer,
      renewCasOnly: _isReauth,
      username: account,
      password: password,
      vPassword: _sharedPassword ? null : vPassword,
      passwordsShared: _sharedPassword,
      myCaptcha: _myCaptchaCtrl.text.trim(),
      vCaptcha: _vCaptchaCtrl.text.trim(),
      rememberMe: true,
    );
    if (!mounted) return;

    setState(() {
      _submitting = false;
      _outcome = outcome;
      _formError = outcome.fatal;
    });
    if (outcome.canContinue) {
      if (widget.includeCareer && !outcome.vOk) {
        await showCareerRollback(
          context,
          outcome.vMessage.isEmpty ? '职业平台授权未完成' : outcome.vMessage,
        );
        if (!mounted) return;
      }
      if (Platform.isAndroid) {
        try {
          final notifications = NotificationService();
          if (!await notifications.areAndroidNotificationsEnabled() &&
              !await notifications.requestAndroidPermission()) {
            ToastHost().show('请在系统设置中开启通知，以便收到登录到期前的提醒。');
          }
        } catch (_) {
          ToastHost().show('请检查系统通知权限，以便收到到期提醒。');
        }
      }
      if (mounted) widget.onSuccess?.call(outcome, outcome.allOk);
    } else {
      for (final c in [_myCaptchaCtrl, _vCaptchaCtrl]) {
        c.clear();
      }
      unawaited(_loadCaptcha("my"));
      if (widget.includeCareer) unawaited(_loadCaptcha("v"));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final padding = widget.compact
        ? const EdgeInsets.symmetric(horizontal: 2, vertical: 4)
        : const EdgeInsets.all(20);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        borderRadius: AppShape.outer,
        color: AppShape.groupFill(scheme),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _isReauth ? '需要重新登录' : '登录校园账号',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w500,
              color: scheme.onSurface,
            ),
          ),
          if (_isReauth) ...[
            const SizedBox(height: 6),
            Text(
              '自动填充取自程序本地读取的登录信息，不会上传到云端。',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: scheme.onSurface.withValues(alpha: .6),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            children: [
              const Text('校外可使用学校 VPN'),
              TextButton(
                onPressed: () async {
                  final opened = await openExternalUrl(
                    'https://rvpn.ruc.edu.cn',
                  );
                  if (!opened && mounted) ToastHost().show('无法打开链接');
                },
                child: const Text(
                  '点击此处↗\uFE0E',
                  style: TextStyle(decoration: TextDecoration.underline),
                ),
              ),
            ],
          ),
          const Text('首次配置后，后续直接连接即可。'),
          const SizedBox(height: 14),
          _field(
            controller: _accountCtrl,
            label: '学号',
            hint: '请输入学号',
            icon: Icons.badge_rounded,
            keyboardType: TextInputType.number,
            formatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Za-z]')),
            ],
          ),
          if (widget.includeCareer) ...[
            const SizedBox(height: 10),
            _sharedPasswordToggle(scheme),
          ],
          const SizedBox(height: 10),
          if (_sharedPassword)
            _passwordField(
              controller: _passwordCtrl,
              label: _isReauth ? '数智密码' : '密码',
              hint: '请输入密码',
              obscure: _hidePassword,
              onToggle: () => setState(() => _hidePassword = !_hidePassword),
            )
          else ...[
            _passwordField(
              controller: _passwordCtrl,
              label: '数智密码',
              hint: '请输入数智密码',
              obscure: _hidePassword,
              onToggle: () => setState(() => _hidePassword = !_hidePassword),
            ),
            const SizedBox(height: 10),
            _passwordField(
              controller: _vPasswordCtrl,
              label: '微密码',
              hint: '请输入微密码',
              obscure: _hideVPassword,
              onToggle: () => setState(() => _hideVPassword = !_hideVPassword),
            ),
          ],
          if (_myCaptcha?.required != false) ...[
            const SizedBox(height: 10),
            _captchaRow(
              scheme: scheme,
              label: '数智验证码',
              controller: _myCaptchaCtrl,
              image: _myCaptcha?.image ?? '',
              loading: _myCaptchaLoading,
              error: _myCaptchaError,
              onRefresh: () => _loadCaptcha('my'),
            ),
          ],
          if (widget.includeCareer && _vCaptcha?.required != false) ...[
            const SizedBox(height: 10),
            _captchaRow(
              scheme: scheme,
              label: '微验证码',
              controller: _vCaptchaCtrl,
              image: _vCaptcha?.image ?? '',
              loading: _vCaptchaLoading,
              error: _vCaptchaError,
              onRefresh: () => _loadCaptcha('v'),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              shape: const StadiumBorder(),
            ),
            child: _submitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Text(_isReauth ? '重新登录' : '登录'),
          ),
          if (_submitting || _outcome != null) ...[
            const SizedBox(height: 14),
            _progressBlock(scheme),
          ],
          if (_formError != null && _formError!.isNotEmpty) ...[
            const SizedBox(height: 10),
            _messageCard(scheme, _formError!, isError: true),
          ],
          if (_outcome != null && _outcome!.credentialWarning != null) ...[
            const SizedBox(height: 8),
            _messageCard(scheme, _outcome!.credentialWarning!, isError: false),
          ],
        ],
      ),
    );
  }

  Widget _sharedPasswordToggle(ColorScheme scheme) {
    return InkWell(
      borderRadius: AppShape.inner,
      onTap: () => _setSharedPassword(!_sharedPassword),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: _sharedPassword,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (v) => _setSharedPassword(v ?? false),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '数智与微密码一致',
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurface.withValues(alpha: .7),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType? keyboardType,
    List<TextInputFormatter>? formatters,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      inputFormatters: formatters,
      enableSuggestions: false,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, size: 20),
      ),
    );
  }

  Widget _passwordField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required bool obscure,
    required VoidCallback onToggle,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      style: obscure ? const TextStyle(letterSpacing: -1.2) : null,
      keyboardType: TextInputType.visiblePassword,
      enableSuggestions: false,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[\x00-\x7F]')),
      ],
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: const TextStyle(letterSpacing: 0),
        floatingLabelStyle: const TextStyle(letterSpacing: 0),
        hintStyle: const TextStyle(letterSpacing: 0),
        prefixIcon: const Icon(Icons.key_rounded, size: 20),
        suffixIcon: IconButton(
          icon: Icon(
            obscure ? Icons.visibility_off_rounded : Icons.visibility_rounded,
            size: 20,
          ),
          onPressed: onToggle,
        ),
      ),
    );
  }

  Widget _captchaRow({
    required ColorScheme scheme,
    required String label,
    required TextEditingController controller,
    required String image,
    required bool loading,
    required String? error,
    required VoidCallback onRefresh,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                keyboardType: TextInputType.visiblePassword,
                enableSuggestions: false,
                autocorrect: false,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
                ],
                decoration: InputDecoration(
                  labelText: label,
                  hintText: '输入验证码',
                  counterText: '',
                  prefixIcon: const Icon(Icons.verified_rounded, size: 20),
                ),
              ),
            ),
            const SizedBox(width: 12),
            InkWell(
              borderRadius: AppShape.inner,
              onTap: loading ? null : onRefresh,
              child: Container(
                width: 116,
                height: 46,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  borderRadius: AppShape.inner,
                  color: Colors.white,
                ),
                child: loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : image.isEmpty
                    ? Text(
                        '点击获取',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurface.withValues(alpha: .55),
                        ),
                      )
                    : _decodeCaptchaBytes(image) == null
                    ? Text(
                        '点击重试',
                        style: TextStyle(fontSize: 12, color: scheme.error),
                      )
                    : Image.memory(
                        _decodeCaptchaBytes(image)!,
                        width: 108,
                        height: 42,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
              ),
            ),
          ],
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 4),
            child: Text(
              error,
              style: TextStyle(fontSize: 11.5, color: scheme.error),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 4),
            child: Text(
              '看不清？点击图片刷新验证码',
              style: TextStyle(
                fontSize: 11.5,
                color: scheme.onSurface.withValues(alpha: .5),
              ),
            ),
          ),
      ],
    );
  }

  static Uint8List? _decodeCaptchaBytes(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final payload = trimmed.contains(',') ? trimmed.split(',').last : trimmed;
      final bytes = base64Decode(payload);
      return bytes.isEmpty ? null : bytes;
    } on FormatException {
      return null;
    }
  }

  Widget _statusRow({
    required ColorScheme scheme,
    required String label,
    required String value,
    required Color valueColor,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 76,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: scheme.onSurface.withValues(alpha: .6),
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: valueColor,
            ),
          ),
        ),
      ],
    );
  }

  Widget _progressBlock(ColorScheme scheme) {
    final outcome = _outcome;
    final myValue = _submitting
        ? '正在登录…'
        : outcome == null
        ? '等待中'
        : outcome.myOk
        ? '已登录 ✓'
        : '未登录';
    final vOkDisplay = outcome?.vOk == true;
    final vValue = _submitting
        ? '正在登录…'
        : outcome == null
        ? '等待中'
        : vOkDisplay
        ? '已登录 ✓'
        : '未登录';
    final hasFatal = outcome?.fatal != null && outcome!.fatal!.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statusRow(
          scheme: scheme,
          label: '数智',
          value: myValue,
          valueColor: _submitting || outcome?.myOk != true
              ? scheme.onSurface.withValues(alpha: .7)
              : scheme.primary,
        ),
        if (widget.includeCareer) const SizedBox(height: 6),
        if (widget.includeCareer)
          _statusRow(
            scheme: scheme,
            label: '微平台',
            value: vValue,
            valueColor: _submitting || !vOkDisplay
                ? scheme.onSurface.withValues(alpha: .7)
                : scheme.primary,
          ),
        if (!hasFatal &&
            outcome != null &&
            !outcome.myOk &&
            outcome.myMessage.isNotEmpty) ...[
          const SizedBox(height: 8),
          _messageCard(scheme, '数智：${outcome.myMessage}', isError: true),
        ],
        if (!hasFatal &&
            outcome != null &&
            widget.includeCareer &&
            !outcome.vOk &&
            outcome.vMessage.isNotEmpty) ...[
          const SizedBox(height: 8),
          _messageCard(
            scheme,
            outcome.canContinue
                ? '数智已登录。职业规划讲座已关闭，可稍后在设置-高级内开启。'
                : '微平台：${outcome.vMessage}',
            isError: !outcome.canContinue,
          ),
        ],
      ],
    );
  }

  Widget _messageCard(
    ColorScheme scheme,
    String message, {
    required bool isError,
  }) {
    final color = isError ? scheme.error : scheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: AppShape.inner,
        color: color.withValues(alpha: .10),
      ),
      child: Text(
        message,
        style: TextStyle(fontSize: 12.5, height: 1.45, color: color),
      ),
    );
  }
}
