import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import '../actions/oobe_test_actions.dart';
import '../models/oobe_models.dart';
import '../services/oobe_flow_resolver.dart';

/// 一次预览会话的页面导航与临时状态。
///
/// 每个实例只属于一个预览会话，不写磁盘；由 [OobeScreen] 路径级 Theme 与
/// 局部控件消费。会话结束调用 [dispose] 释放监听。
class OobeSession {
  OobeSession({
    required this.mode,
    required this.resolution,
    required this.platform,
    required this.testState,
    required this.themeState,
  }) : pages = _flatten(resolution) {
    _executor = OobeTestActionExecutor(onNavigationAction: _onNavigationAction);
    adapter = OobeMockBusinessAdapter(testState, _notify);
    for (final page in pages) {
      adapter.bindControls(page.config.controls);
    }
  }

  final OobeMode mode;
  final OobeFlowResolution resolution;
  final String platform;
  final OobeTestSessionState testState;
  final OobePreviewThemeState themeState;
  List<OobePage> pages;
  late final List<OobePage> _sourcePages = List<OobePage>.of(pages);
  late final OobeTestActionExecutor _executor;
  late final OobeMockBusinessAdapter adapter;

  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  bool _disposed = false;

  int _index = 0;
  int get currentIndex => _index;
  int get pageCount => pages.length;
  bool get isEmpty => pages.isEmpty;
  OobePage? get currentPage => pages.isEmpty ? null : pages[_index];

  /// 当前页面是否可前进（普通介绍页可随时翻页）。
  bool get canGoNext => _index < pages.length - 1;

  void _notify() {
    if (!_disposed) revision.value++;
  }

  void goTo(int index) {
    if (_disposed || pages.isEmpty) return;
    final target = index.clamp(0, pages.length - 1);
    if (target == _index) return;
    _index = target;
    _notify();
  }

  void next() {
    if (canGoNext) goTo(_index + 1);
  }

  void previous() {
    if (_index > 0) goTo(_index - 1);
  }

  void execute(OobeActionId action) => _executor.execute(action, testState);

  void _onNavigationAction(OobeActionId action) {
    switch (action) {
      case OobeActionId.next:
        if (canGoNext) {
          next();
        } else {
          onExitRequested?.call();
        }
      case OobeActionId.enableReminder:
        next();
      case OobeActionId.previous:
        previous();
      case OobeActionId.skip:
      case OobeActionId.finish:
      case OobeActionId.close:
        onExitRequested?.call();
      case OobeActionId.openFeature:
      case OobeActionId.openSettings:
      case OobeActionId.setWorkMode:
      case OobeActionId.openReleaseNotes:
      case OobeActionId.selectTheme:
      case OobeActionId.addWidget:
      case OobeActionId.requestNotificationPermission:
      case OobeActionId.requestBackgroundPermission:
        break;
    }
  }

  /// 根据测试内的使用模式动态筛选当前页之后的设置页。
  void applyWorkMode(String workMode, OobeConfigBundle bundle) {
    if (_disposed || mode != OobeMode.onboarding || pages.isEmpty) return;
    final full = OobeFlowResolver().flatten(
      const OobeFlowResolver().resolveTest(
        mode: OobeMode.onboarding,
        bundle: bundle,
        platform: platform,
        workMode: workMode,
      ),
    );
    final allowed = {for (final p in full) p.id};
    final currentIndex = _sourcePages.indexWhere(
      (p) => p.id == pages[_index].id,
    );
    if (currentIndex < 0) return;
    final nextPages = [
      ..._sourcePages.take(currentIndex + 1),
      ..._sourcePages
          .skip(currentIndex + 1)
          .where((p) => allowed.contains(p.id)),
    ];
    if (nextPages.length == pages.length &&
        nextPages.every((p) => pages.contains(p)))
      return;
    pages = nextPages;
    _index = currentIndex;
    _notify();
  }

  /// 由外层设置：结束或跳过预览时关闭路由并恢复进入前界面。
  VoidCallback? onExitRequested;

  static List<OobePage> _flatten(OobeFlowResolution r) => [
    if (r.welcome != null) r.welcome!,
    ...r.pages,
    if (r.summary != null) r.summary!,
  ];

  void dispose() {
    _disposed = true;
    revision.dispose();
    themeState.reset();
  }
}
