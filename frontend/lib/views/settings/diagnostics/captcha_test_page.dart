/// 开发者诊断：验证码本地识读检测。
///
/// 仅在拉取 2 张验证码图片时访问网络（使用临时会话，不影响现有登录态）；
/// 识读全程调用本机 [CaptchaSolver] 离线完成，不回传任何识读结果。
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../backend/auth/captcha_solver.dart';
import '../../../backend/auth/cas_login.dart';
import '../../../core/theme/app_theme.dart';
import '../../../widgets/secondary_app_bar.dart';
import '../../../widgets/settings/settings_components.dart';

class _CaptchaRun {
  const _CaptchaRun({
    required this.index,
    required this.result,
    required this.durationMs,
  });

  final int index;
  final CaptchaResult result;
  final int durationMs;
}

class _CaptchaSample {
  const _CaptchaSample({
    required this.index,
    required this.bytes,
    required this.runs,
  });

  final int index;
  final Uint8List bytes;
  final List<_CaptchaRun> runs;
}

class CaptchaTestPage extends StatefulWidget {
  const CaptchaTestPage({super.key});

  @override
  State<CaptchaTestPage> createState() => _CaptchaTestPageState();
}

class _CaptchaTestPageState extends State<CaptchaTestPage> {
  static const int _imageCount = 2;
  static const int _attemptsPerImage = 5;

  bool _running = false;
  String? _error;
  List<_CaptchaSample> _samples = const <_CaptchaSample>[];

  Future<void> _startTest() async {
    if (_running) return;
    setState(() {
      _running = true;
      _error = null;
      _samples = const <_CaptchaSample>[];
    });

    try {
      final fetched = <Uint8List>[];
      for (var i = 0; i < _imageCount; i++) {
        // 每张图使用独立临时会话，不触碰用户正式登录状态或凭据。
        final session = CasLogin.newSession();
        try {
          final (bytes, _) = await CasLogin.fetchCaptcha(session);
          fetched.add(bytes);
        } finally {
          session.close();
        }
      }

      if (!mounted) return;
      final samples = <_CaptchaSample>[];
      for (var i = 0; i < fetched.length; i++) {
        final bytes = fetched[i];
        final runs = <_CaptchaRun>[];
        for (var j = 0; j < _attemptsPerImage; j++) {
          final sw = Stopwatch()..start();
          final result = CaptchaSolver.instance.solveCas(bytes);
          sw.stop();
          runs.add(
            _CaptchaRun(
              index: j + 1,
              result: result,
              durationMs: sw.elapsedMilliseconds,
            ),
          );
        }
        samples.add(_CaptchaSample(index: i + 1, bytes: bytes, runs: runs));
      }

      if (!mounted) return;
      setState(() {
        _samples = samples;
        _running = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = '拉取验证码失败，请检查网络连接。';
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final safe = MediaQuery.paddingOf(context);
    return Scaffold(
      appBar: const SecondaryAppBar(title: '验证码检测'),
      extendBodyBehindAppBar: false,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, safe.bottom + 24),
        children: [
          FilledButton.icon(
            onPressed: _running ? null : _startTest,
            icon: _running
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow_rounded, size: 18),
            label: Text(_running ? '检测中' : '开始检测'),
          ),
          const SizedBox(height: 10),
          Text(
            '仅下载验证码时联网，识读过程完全在本机完成且不回传结果。',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            SettingsGroup(
              padding: const EdgeInsets.all(16),
              child: Text(
                _error!,
                style: TextStyle(fontSize: 13.5, color: cs.error),
              ),
            ),
          ],
          for (final sample in _samples) ...[
            const SizedBox(height: AppShape.gapSection),
            SettingsSectionTitle(
              title: '验证码 ${sample.index}',
              icon: Icons.image_rounded,
            ),
            const SizedBox(height: 10),
            SettingsGroup(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: ClipRRect(
                  borderRadius: AppShape.inner,
                  child: Image.memory(
                    sample.bytes,
                    height: 68,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.none,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SegmentedSettingsGroup(
              children: [
                for (final run in sample.runs)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 60,
                          child: Text(
                            '第 ${run.index} 次',
                            style: TextStyle(
                              fontSize: 13,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            run.result.text.isEmpty ? '未识出' : run.result.text,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.5,
                              color: cs.onSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        Text(
                          '${run.durationMs} ms',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          run.result.confident ? '可信' : '待核对',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: run.result.confident
                                ? AppTheme.success
                                : Colors.orange,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
