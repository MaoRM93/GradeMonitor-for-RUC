import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../../backend/storage/credentials_storage.dart';
import '../../backend/utils/http_session.dart';

class CareerHours {
  static const _platform = 'https://career.ruc.edu.cn';
  static const _identity = 'https://v.ruc.edu.cn';
  static const _credentials = 'career-oauth-credentials';
  static const _sessionKey = 'career-oauth-session';

  static Future<num?> query(BuildContext context) async {
    final token = CredentialsStorage.loadSecret(_sessionKey);
    if (token != null) {
      final session = HttpSession();
      try {
        return await _hours(session, token);
      } on _CareerSessionExpired {
        CredentialsStorage.clearSecret(_sessionKey);
      } finally {
        session.close();
      }
    }
    if (!context.mounted) return null;
    return showDialog<num>(
      context: context,
      builder: (_) => const _CareerLoginDialog(),
    );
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

class _CareerLoginDialog extends StatefulWidget {
  const _CareerLoginDialog();

  @override
  State<_CareerLoginDialog> createState() => _CareerLoginDialogState();
}

class _CareerLoginDialogState extends State<_CareerLoginDialog> {
  final _session = HttpSession();
  final _account = TextEditingController();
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
    final saved = CredentialsStorage.loadSecret(CareerHours._credentials);
    if (saved != null) {
      try {
        final map = jsonDecode(saved) as Map;
        _account.text = map['account'] as String;
        _password.text = map['password'] as String;
      } on Object {
        // Treat invalid saved credentials as empty.
      }
    }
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
      final response = await _session.get(authorize.toString());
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
      final login = await _session.get(frameUrl.toString());
      _csrf = html
          .parse(login.text)
          .querySelector('#csrftoken')
          ?.attributes['value'];
      if (_csrf == null) throw const FormatException('Missing CSRF token');
      final result = await _session.get(
        '${CareerHours._identity}/auth/captcha',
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

  Uri _redirect(HttpSessionResponse response) {
    final location = response.header('location');
    if (location == null) throw const FormatException('Missing OAuth redirect');
    return Uri.parse(response.url).resolve(location);
  }

  Future<void> _submit() async {
    final account = _account.text.trim();
    final password = _password.text;
    final code = _code.text.trim();
    if (_busy ||
        _challenge == null ||
        account.isEmpty ||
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
      final hours = await CareerHours._hours(_session, token);
      if (!mounted) return;
      CredentialsStorage.saveSecret(
        CareerHours._credentials,
        jsonEncode({'account': account, 'password': password}),
      );
      CredentialsStorage.saveSecret(CareerHours._sessionKey, token);
      Navigator.of(context).pop(hours);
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
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('使用微人大登录'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _account,
              decoration: const InputDecoration(labelText: '账号'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(labelText: '密码'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _code,
                    decoration: const InputDecoration(labelText: '验证码'),
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                const SizedBox(width: 12),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: _busy
                      ? null
                      : () {
                          setState(() {
                            _busy = true;
                            _failed = false;
                            _challenge = null;
                          });
                          _code.clear();
                          _refresh();
                        },
                  child: SizedBox(
                    width: 100,
                    height: 48,
                    child: _busy
                        ? const Center(
                            child: SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : _image == null
                        ? const Icon(Icons.refresh)
                        : DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Image.memory(_image!, fit: BoxFit.contain),
                            ),
                          ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              '使用微人大登录是因为职业发展平台尚未接入 CAS 数智系统的统一认证体系，您必须在校园网环境下或是使用回校的虚拟专用网以登录微人大。',
              style: TextStyle(
                color: _failed ? colors.error : colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _busy || _challenge == null ? null : _submit,
          child: const Text('好'),
        ),
      ],
    );
  }
}
