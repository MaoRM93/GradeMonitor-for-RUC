import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../../backend/auth/cas_login.dart';
import '../../backend/auth/login_manager.dart';
import '../../backend/auth/session_store.dart';
import '../../backend/utils/http_session.dart';
import '../../core/service/feature_gate_service.dart';
import 'career_hours.dart';

typedef PolicyScores = ({int lecture, int seminar});

class PolicyPoints {
  static const _origin = 'https://xwzx.ruc.edu.cn';
  int? _epoch;
  var _session = CasLogin.newSession();
  String? _sessionAccount;

  static bool get _enabled => FeatureGateService.instance.isEnabled(
    FeatureGateService.flag1101PolicyPoints,
  );

  void close() => _session.close();

  Future<PolicyScores?> query(BuildContext context, String account) async {
    if (!_enabled) return null;
    if (account.isEmpty) throw StateError('请先登录 GradeMonitor');
    if (_sessionAccount != account || _epoch != TeachingAuth.epoch) {
      _epoch = TeachingAuth.epoch;
      _session.close();
      _session = CasLogin.newSession();
      _sessionAccount = account;
      if (TeachingAuth.owns(account, SessionStore.load())) {
        SessionStore.applyToSession(_session, CasLogin.casHost);
      }
    }
    final expected = TeachingAuth.epoch;
    final scores = await _fetch(account);
    if (expected != TeachingAuth.epoch) return null;
    if (scores != null || !context.mounted || !_enabled) return scores;
    final result = await showDialog<PolicyScores>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PolicyLogin(points: this, account: account),
    );
    return expected == TeachingAuth.epoch ? result : null;
  }

  Future<PolicyScores?> _fetch(String account) async {
    if (!_enabled) return null;
    final response = await _session.post(
      '$_origin/campus/StudentScore/searchScoreList',
      formData: {'xh': account, 'name': ''},
      headers: {'Accept': 'application/json', 'Referer': '$_origin/campus'},
      allowRedirects: false,
    );
    if (response.statusCode != 200) return null;
    final Object? body;
    try {
      body = response.json;
    } on FormatException {
      return null;
    }
    final rows = body is Map ? body['qtcjd'] : null;
    if (rows is! List) return null;
    for (final row in rows.whereType<Map>()) {
      if (row['name'] != '形势与政策课积分') continue;
      final names = row['columname'];
      final values = row['score'];
      if (names is! List || values is! List) return null;
      int? read(String name) {
        final index = names.indexOf(name);
        return index >= 0 && index < values.length
            ? int.tryParse(values[index].toString())
            : null;
      }

      final lecture = read('形势与政策讲座参与分');
      final seminar = read('形势与政策研讨参与分');
      if (lecture != null && seminar != null) {
        return (lecture: lecture, seminar: seminar);
      }
    }
    return null;
  }

  Future<HttpSessionResponse> _open(Uri url) async {
    for (var hop = 0; hop < 16; hop++) {
      if (!_enabled ||
          (url.origin != _origin && url.origin != CasLogin.casBase)) {
        throw StateError('学务中心登录跳转地址异常');
      }
      final response = await _session.get(
        url.toString(),
        allowRedirects: false,
      );
      final location = response.header('location');
      if (response.statusCode < 300 ||
          response.statusCode >= 400 ||
          location == null) {
        return response;
      }
      url = url.resolve(location);
    }
    throw StateError('学务中心登录跳转次数过多');
  }
}

class _PolicyLogin extends StatefulWidget {
  const _PolicyLogin({required this.points, required this.account});
  final PolicyPoints points;
  final String account;

  @override
  State<_PolicyLogin> createState() => _PolicyLoginState();
}

class _PolicyLoginState extends State<_PolicyLogin> {
  late final _account = TextEditingController(text: widget.account);
  final _password = TextEditingController();
  final _code = TextEditingController();
  Uri? _loginUrl;
  String? _execution;
  Uint8List? _image;
  bool _busy = true;
  bool _casAccepted = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _account.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _queryAfterSignIn() async {
    setState(() {
      _busy = true;
      _error = null;
      _execution = null;
      _image = null;
    });
    // The service can issue its session cookie before the final page loads.
    // Give the score endpoint a short opportunity to see that session.
    for (var attempt = 0; attempt < 3 && mounted; attempt++) {
      try {
        final scores = await widget.points._fetch(widget.account);
        if (!mounted) return;
        if (scores != null) {
          Navigator.of(context).pop(scores);
          return;
        }
      } on Exception {
        // A transient transport error can be retried without another CAS POST.
      }
      if (attempt < 2 && mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 450));
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = '暂未查到积分，请点击刷新重试。';
    });
  }

  Future<void> _refresh() async {
    _code.clear();
    setState(() {
      _busy = true;
      _execution = null;
      _image = null;
    });
    try {
      final points = widget.points;
      final page = await points._open(
        Uri.parse('${PolicyPoints._origin}/Login?url=/campus'),
      );
      final url = Uri.parse(page.url);
      if (url.origin == PolicyPoints._origin) {
        final scores = await points._fetch(widget.account);
        if (scores == null) throw StateError('学务中心未返回形势与政策课积分');
        if (mounted) Navigator.of(context).pop(scores);
        return;
      }
      if (url.origin != CasLogin.casBase || url.path != '/cas/login') {
        throw StateError('CAS 登录页地址异常');
      }
      final execution = html
          .parse(page.text)
          .querySelector('input[name="execution"]')
          ?.attributes['value'];
      if (execution == null || execution.isEmpty) {
        throw StateError('CAS 登录表单缺少参数');
      }
      final image = await points._session.get(
        CasLogin.casCaptcha,
        headers: {'Referer': url.toString()},
        allowRedirects: false,
      );
      if (image.statusCode != 200 || image.bodyBytes.isEmpty) {
        throw StateError('验证码加载失败');
      }
      if (!mounted) return;
      setState(() {
        _loginUrl = url;
        _execution = execution;
        _image = image.bodyBytes;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = '未能打开学务中心登录或获取积分，请点击验证码区域重试。';
        _busy = false;
      });
    }
  }

  Future<void> _submit() async {
    final url = _loginUrl;
    final execution = _execution;
    if (!PolicyPoints._enabled || _busy || url == null || execution == null)
      return;
    if (_account.text.trim() != widget.account ||
        _password.text.isEmpty ||
        _code.text.trim().isEmpty) {
      setState(() => _error = '请填写当前账号的密码和验证码。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final points = widget.points;
      final response = await points._session.post(
        url.toString(),
        formData: {
          'username': widget.account,
          'password': _password.text,
          'authcode': _code.text.trim(),
          'rememberMe': 'false',
          'execution': execution,
          '_eventId': 'submit',
          'loginType': '1',
          'submit': '登 录',
        },
        headers: {'Referer': url.toString()},
        allowRedirects: false,
      );
      final location = response.header('location');
      if (response.statusCode != 302 || location == null) {
        throw StateError('CAS 未完成登录');
      }
      _casAccepted = true;
      try {
        await points._open(url.resolve(location));
      } on Exception {
        // The score endpoint verifies whether the callback established a session.
      } on StateError {
        // Keep the redirect allowlist even if the final landing URL is unexpected.
      }
    } catch (_) {
      if (!mounted) return;
      _error = 'CAS 登录未完成，请检查密码和验证码后重试。';
      await _refresh();
      return;
    }
    if (mounted) await _queryAfterSignIn();
  }

  @override
  Widget build(BuildContext context) => ProgressLoginDialog(
    title: '使用My.系统登录',
    message: _error,
    account: _account,
    accountReadOnly: true,
    password: _password,
    code: _code,
    busy: _busy,
    failed: _error != null,
    ready: _execution != null,
    image: _image,
    submit: _submit,
    refresh: _casAccepted ? _queryAfterSignIn : _refresh,
  );
}
