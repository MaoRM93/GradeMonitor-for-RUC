import '../../backend/auth/login_manager.dart' show TeachingAuth;
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../../backend/utils/http_session.dart';
import '../../core/service/feature_gate_service.dart';

class CareerHours {
  static const _platform = 'https://career.ruc.edu.cn';
  static const _identity = 'https://v.ruc.edu.cn';
  int? _epoch;
  String? _account;
  String? _token;

  static bool get _enabled => FeatureGateService.instance.isEnabled(
    FeatureGateService.flag1100CareerHours,
  );

  Future<num?> query(BuildContext context, String account) async {
    if (!_enabled) return null;
    final expected = TeachingAuth.epoch;
    if (_account != account || _epoch != expected) {
      _epoch = expected;
      _account = account;
      _token = null;
    }
    final token = _token;
    if (token != null) {
      final session = HttpSession();
      try {
        final hours = await _hours(session, token);
        return expected == TeachingAuth.epoch && _account == account
            ? hours
            : null;
      } on _CareerSessionExpired {
        _token = null;
      } finally {
        session.close();
      }
    }
    if (!context.mounted || !_enabled) return null;
    final result = await showDialog<({num hours, String token})>(
      context: context,
      builder: (_) => _CareerLoginDialog(account: account),
    );
    if (expected != TeachingAuth.epoch ||
        result == null ||
        !_enabled ||
        _account != account)
      return null;
    _token = result.token;
    return result.hours;
  }

  static Future<num> _hours(HttpSession session, String token) async {
    final response = await session.get(
      '$_platform/api/v2/activity/stu/period-total',
      headers: {'Authorization': 'Bearer $token'},
      allowRedirects: false,
    );
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const _CareerSessionExpired();
    }
    if (response.statusCode != 200) {
      throw StateError('Career hours request failed');
    }
    final body = response.json;
    final data = body is Map ? body['data'] : null;
    final value = data is Map ? data['periodTotal'] : null;
    final hours = value is num ? value : num.tryParse(value?.toString() ?? '');
    if (hours == null || !hours.isFinite || hours < 0) {
      throw const FormatException('Invalid career hours');
    }
    return hours;
  }
}

class _CareerSessionExpired implements Exception {
  const _CareerSessionExpired();
}

Future<String?> showCareerLectureLogin(
  BuildContext context,
  String account,
) async {
  final epoch = TeachingAuth.epoch;
  final token = await showDialog<String>(
    context: context,
    builder: (_) => _CareerLoginDialog(account: account, lectures: true),
  );
  return epoch == TeachingAuth.epoch ? token : null;
}

class _CareerLoginDialog extends StatefulWidget {
  const _CareerLoginDialog({required this.account, this.lectures = false});
  final bool lectures;

  final String account;

  @override
  State<_CareerLoginDialog> createState() => _CareerLoginDialogState();
}

class _CareerLoginDialogState extends State<_CareerLoginDialog> {
  bool get _enabled => widget.lectures || CareerHours._enabled;
  final _session = HttpSession();
  late final _account = TextEditingController(text: widget.account);
  final _password = TextEditingController();
  final _code = TextEditingController();
  Uri? _authorize;
  String? _csrf;
  String? _challenge;
  Uint8List? _image;
  bool _busy = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _session.close();
    _account.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!_enabled) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    try {
      final entry = await _session.get(
        '${CareerHours._platform}/oauth/authorization',
        allowRedirects: false,
      );
      final authorize = _redirect(entry);
      if (authorize.origin != CareerHours._identity ||
          authorize.path != '/oauth2/authorize') {
        throw StateError('Unexpected OAuth authorization endpoint');
      }
      _authorize = authorize;
      final response = await _getIdentity(authorize);
      if (Uri.parse(response.url).origin != CareerHours._identity) {
        throw StateError('Unexpected OAuth login host');
      }
      final document = html.parse(response.text);
      final frame = document.querySelector('iframe[src*="/auth/login"]');
      final framePath = frame?.attributes['src'];
      final frameUrl = framePath == null
          ? Uri.parse('${CareerHours._identity}/auth/login').replace(
              queryParameters: {
                'proxy': 'true',
                'redirect_uri': _authorize.toString(),
              },
            )
          : Uri.parse(response.url).resolve(framePath);
      if (frameUrl.origin != CareerHours._identity ||
          frameUrl.path != '/auth/login') {
        throw StateError('Unexpected OAuth login frame');
      }
      final login = await _getIdentity(frameUrl);
      _csrf = html
          .parse(login.text)
          .querySelector('#csrftoken')
          ?.attributes['value'];
      if (_csrf == null) throw const FormatException('Missing CSRF token');
      final result = await _getIdentity(
        Uri.parse('${CareerHours._identity}/auth/captcha'),
      );
      final data = result.json as Map;
      if (data['check'] == 'no') {
        if (mounted) {
          setState(() {
            _challenge = '';
            _image = null;
            _busy = false;
          });
        }
        return;
      }
      final encoded = data['b64s'] as String;
      final image = base64Decode(encoded.substring(encoded.indexOf(',') + 1));
      if (!mounted) return;
      setState(() {
        _challenge = data['id'] as String;
        _image = image;
        _busy = false;
      });
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  Future<HttpSessionResponse> _getIdentity(Uri url) async {
    for (var hop = 0; hop < 8; hop++) {
      if (url.origin != CareerHours._identity || !_enabled) {
        throw StateError('Unexpected identity request');
      }
      final response = await _session.get(
        url.toString(),
        allowRedirects: false,
      );
      if (response.statusCode < 300 || response.statusCode >= 400) {
        return response;
      }
      url = _redirect(response);
    }
    throw StateError('Too many identity redirects');
  }

  Uri _redirect(HttpSessionResponse response) {
    final location = response.header('location');
    if (location == null) throw const FormatException('Missing OAuth redirect');
    return Uri.parse(response.url).resolve(location);
  }

  Future<void> _submit() async {
    final account = _account.text.trim();
    final password = _password.text;
    final code = _code.text.trim();
    if (!_enabled ||
        _busy ||
        _challenge == null ||
        account.isEmpty ||
        (widget.account.isNotEmpty && account != widget.account) ||
        password.isEmpty ||
        (_challenge!.isNotEmpty && code.isEmpty)) {
      return;
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final response = await _session.post(
        '${CareerHours._identity}/auth/login',
        allowRedirects: false,
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/json',
        },
        jsonBody: {
          'username': 'ruc:$account',
          'password': password,
          'code': code,
          'remember_me': 'true',
          'redirect_uri': Uri.encodeComponent(_authorize.toString()),
          'twofactor_password': '',
          'twofactor_recovery': '',
          'token': _csrf,
          'captcha_id': _challenge,
        },
      );
      if (response.statusCode != 200) throw StateError('OAuth login failed');
      final redirect = (response.json as Map)['redirect_uri'] as String;
      final authorize = Uri.parse(response.url).resolve(redirect);
      if (authorize.origin != CareerHours._identity ||
          authorize.path != '/oauth2/authorize') {
        throw StateError('Unexpected OAuth authorization redirect');
      }
      final callback = _redirect(
        await _session.get(authorize.toString(), allowRedirects: false),
      );
      if (callback.origin != CareerHours._platform ||
          callback.path != '/oauth/callback') {
        throw StateError('Unexpected OAuth callback');
      }
      final landing = _redirect(
        await _session.get(callback.toString(), allowRedirects: false),
      );
      if (landing.origin != CareerHours._platform) {
        throw StateError('Unexpected OAuth landing');
      }
      final token = Uri.splitQueryString(
        Uri.parse(landing.fragment).query,
      )['token'];
      if (token == null || token.isEmpty) {
        throw const FormatException('Missing platform session');
      }
      if (!mounted) return;
      if (widget.lectures) {
        Navigator.of(context).pop(token);
        return;
      }
      final hours = await CareerHours._hours(_session, token);
      if (!mounted) return;
      if (!_enabled) {
        Navigator.of(context).pop();
        return;
      }
      Navigator.of(context).pop((hours: hours, token: token));
    } on Object {
      if (!mounted) return;
      _code.clear();
      setState(() {
        _failed = true;
        _challenge = null;
      });
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ProgressLoginDialog(
      title: widget.lectures ? '登录职业平台' : '使用V. 系统登录',
      message: widget.lectures
          ? (_failed ? '登录失败，请检查校园网连接或登录信息。' : null)
          : '使用V. 系统登录是因为职业发展平台尚未接入 CAS 数智系统的统一认证体系，您必须在校园网环境下或是使用回校的虚拟专用网以登录V. 系统。',
      account: _account,
      accountReadOnly: widget.account.isNotEmpty,
      password: _password,
      code: _code,
      busy: _busy,
      failed: _failed,
      ready: _challenge != null,
      image: _image,
      submit: _submit,
      refresh: () {
        setState(() {
          _busy = true;
          _failed = false;
          _challenge = null;
        });
        _code.clear();
        _refresh();
      },
    );
  }
}

class ProgressLoginDialog extends StatelessWidget {
  const ProgressLoginDialog({
    super.key,
    required this.title,
    required this.message,
    required this.account,
    this.accountReadOnly = false,
    required this.password,
    required this.code,
    required this.busy,
    required this.failed,
    required this.ready,
    required this.image,
    required this.submit,
    required this.refresh,
  });

  final String title;
  final String? message;
  final bool accountReadOnly;
  final TextEditingController account, password, code;
  final bool busy, failed, ready;
  final Uint8List? image;
  final VoidCallback submit, refresh;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(title),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: account,
              readOnly: accountReadOnly,
              decoration: const InputDecoration(labelText: '账号'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: password,
              obscureText: true,
              decoration: const InputDecoration(labelText: '密码'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: code,
                    decoration: const InputDecoration(labelText: '验证码'),
                    onSubmitted: (_) => submit(),
                  ),
                ),
                const SizedBox(width: 12),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: busy ? null : refresh,
                  child: SizedBox(
                    width: 100,
                    height: 48,
                    child: busy
                        ? const Center(
                            child: SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : image == null
                        ? const Icon(Icons.refresh)
                        : DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Image.memory(image!, fit: BoxFit.contain),
                            ),
                          ),
                  ),
                ),
              ],
            ),
            if (message case final text?) ...[
              const SizedBox(height: 16),
              Text(
                text,
                style: TextStyle(
                  color: failed ? colors.error : colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: busy || !ready ? null : submit,
          child: const Text('好'),
        ),
      ],
    );
  }
}
