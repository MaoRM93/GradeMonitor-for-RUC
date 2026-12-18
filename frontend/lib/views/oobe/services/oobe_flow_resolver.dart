import 'dart:io' show Platform;

import '../models/oobe_models.dart';
import 'oobe_version.dart';

/// 当前运行平台标识，与配置中的 platforms 字段一致。
String currentOobePlatform() {
  if (Platform.isAndroid) return 'android';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  if (Platform.isIOS) return 'ios';
  if (Platform.isLinux) return 'linux';
  return 'unknown';
}

/// 一个可直接渲染的 OOBE 页面。
class OobePage {
  const OobePage({
    required this.id,
    required this.config,
    required this.template,
    required this.platforms,
    required this.featureGates,
    required this.workModes,
    required this.allowSkip,
    required this.swipeEnabled,
    this.flowIndex = 0,
  });

  final String id;
  final OobeFeature config;
  final OobeTemplate template;
  final OobePlatformList platforms;
  final List<String> featureGates;
  final List<String> workModes;
  final bool allowSkip;
  final bool swipeEnabled;
  final int flowIndex;

  bool appliesTo(
    String platform,
    bool Function(String) gateEnabled,
    String workMode,
  ) {
    if (!platforms.allows(platform)) return false;
    if (!gateEnabledFor(gateEnabled)) return false;
    if (workModes.isNotEmpty && !workModes.contains(workMode)) return false;
    return true;
  }

  bool gateEnabledFor(bool Function(String) gateEnabled) {
    for (final g in featureGates) {
      if (!gateEnabled(g)) return false;
    }
    return true;
  }
}

/// 解析结果：带页面和以配置为准的提示信息。
class OobeFlowResolution {
  const OobeFlowResolution({
    required this.pages,
    this.welcome,
    this.summary,
    this.release,
  });
  final List<OobePage> pages;
  final OobePage? welcome;
  final OobePage? summary;
  final OobeRelease? release;
  bool get isEmpty => (welcome == null) && pages.isEmpty && (summary == null);
}

/// 正式启动决策：只用于单元测试和未来受控入口，不接入当前启动链路。
enum OobeFormalDecision {
  deferred,
  onboarding,
  release,
  upToDate,
  downgraded,
  noReleaseConfig,
  empty,
  disabled,
}

class OobeFormalPlan {
  const OobeFormalPlan({
    required this.decision,
    required this.pages,
    required this.welcome,
    required this.summary,
    this.newFeatures = const [],
  });
  final OobeFormalDecision decision;
  final List<OobePage> pages;
  final OobePage? welcome;
  final OobePage? summary;
  final List<String> newFeatures;
  bool get shouldShow => pages.isNotEmpty || welcome != null || summary != null;
}

/// 根据模式、版本、平台和功能开关生成页面序列。
///
/// 纯函数式设计，不读写任何真实状态；测试模式与正式模式共用同一套筛选逻辑。
class OobeFlowResolver {
  const OobeFlowResolver();

  /// 测试会话中使用的页面序列；workMode 只影响测试内页面筛选，不写真实设置。
  OobeFlowResolution resolveTest({
    required OobeMode mode,
    required OobeConfigBundle bundle,
    required String platform,
    bool Function(String gateId)? gateEnabled,
    String? releaseVersion,
    String workMode = 'full',
  }) {
    final gates = gateEnabled ?? _allEnabled;
    switch (mode) {
      case OobeMode.onboarding:
        return _resolveOnboarding(bundle, platform, gates, workMode: workMode);
      case OobeMode.allFeatures:
        return _resolveAllFeatures(bundle, platform, gates, workMode: workMode);
      case OobeMode.release:
        final list = bundle.releases.where((r) => r.enabled).toList();
        if (list.isEmpty) return const OobeFlowResolution(pages: []);
        OobeRelease? target;
        if (releaseVersion != null) {
          for (final r in list) {
            if (r.version == releaseVersion) target = r;
          }
        }
        // 测试模式选择最新启用的发布配置；没有则空。
        if (releaseVersion != null && target == null)
          return const OobeFlowResolution(pages: []);
        target ??= list.last;
        return _resolveRelease(
          bundle,
          target,
          platform,
          gates,
          formalState: null,
          fromVersion: null,
          workMode: workMode,
        );
    }
  }

  OobeFlowResolution _resolveOnboarding(
    OobeConfigBundle bundle,
    String platform,
    bool Function(String) gates, {
    String workMode = 'full',
  }) {
    final pages = <OobePage>[];
    OobePage? welcome;
    for (final step in bundle.onboarding.steps) {
      final config = step.config;
      if (config == null || !step.enabled) continue;
      if (!step.platforms.allows(platform)) continue;
      if (!_gatesAllow(step.featureGates, bundle, gates)) continue;
      if (step.id != 'welcome' &&
          step.workModes.isNotEmpty &&
          !step.workModes.contains(workMode))
        continue;
      final page = OobePage(
        id: step.id,
        config: config.copyWith(
          title: config.title.isEmpty ? _fallbackTitle(step.id) : config.title,
        ),
        template: config.template,
        platforms: step.platforms,
        featureGates: step.featureGates,
        workModes: step.workModes,
        allowSkip: step.allowSkip,
        swipeEnabled: step.swipeEnabled,
      );
      if (config.template == OobeTemplate.welcome &&
          welcome == null &&
          step.id == 'welcome') {
        welcome = page;
      } else {
        pages.add(page);
      }
    }
    return OobeFlowResolution(pages: pages, welcome: welcome);
  }

  String _fallbackTitle(String id) => switch (id) {
    'privacy' => '隐私与使用说明',
    'login' => '账号登录',
    'work_mode' => '使用模式',
    'monitor_settings' => '监控设置',
    'notification_settings' => '通知设置',
    'background_settings' => '后台运行',
    'appearance' => '个性化外观',
    'complete' => '完成设置',
    _ => '',
  };

  OobeFlowResolution _resolveAllFeatures(
    OobeConfigBundle bundle,
    String platform,
    bool Function(String) gates, {
    String workMode = 'full',
  }) {
    final indexed = bundle.features.values.toList().asMap().entries.where((
      entry,
    ) {
      final f = entry.value;
      if (!f.enabled || f.visibility != 'public') return false;
      if (!f.platforms.allows(platform)) return false;
      if (!_gatesAllow(f.featureGates, bundle, gates)) return false;
      if (f.workModes.isNotEmpty && !f.workModes.contains(workMode))
        return false;
      return true;
    }).toList();
    indexed.sort((a, b) {
      final p = b.value.priority.compareTo(a.value.priority);
      return p != 0 ? p : a.key.compareTo(b.key);
    });
    final pages = <OobePage>[];
    for (final entry in indexed) {
      final f = entry.value;
      pages.add(
        OobePage(
          id: f.id,
          config: f,
          template: f.template,
          platforms: f.platforms,
          featureGates: f.featureGates,
          workModes: f.workModes,
          allowSkip: f.allowSkip,
          swipeEnabled: f.swipeEnabled,
          flowIndex: pages.length,
        ),
      );
    }
    return OobeFlowResolution(pages: pages);
  }

  OobeFlowResolution _resolveRelease(
    OobeConfigBundle bundle,
    OobeRelease release,
    String platform,
    bool Function(String) gates, {
    required OobeFormalState? formalState,
    required String? fromVersion,
    String workMode = 'full',
  }) {
    final selected = <OobeFeature>[];
    final seenIds = <String>{};
    for (final id in release.features) {
      final base = bundle.features[id];
      if (base == null) continue;
      final feature = release.featureOverrides[id] ?? base;
      if (!feature.enabled || feature.visibility != 'public') continue;
      if (!feature.platforms.allows(platform)) continue;
      if (!_gatesAllow(feature.featureGates, bundle, gates)) continue;
      if (feature.workModes.isNotEmpty && !feature.workModes.contains(workMode))
        continue;
      if (!seenIds.add(id)) continue;
      if (formalState != null) {
        final seen = formalState.seenFeatureRevisions[id];
        if (formalState.seenFeatures.contains(id) && seen == feature.revision)
          continue;
        if (seen != null && seen >= feature.revision) continue;
      }
      selected.add(feature);
    }
    // 优先级降序，同优先级保持 release.features 声明顺序。
    final order = {for (var i = 0; i < selected.length; i++) selected[i].id: i};
    selected.sort((a, b) {
      final p = b.priority.compareTo(a.priority);
      return p != 0 ? p : order[a.id]!.compareTo(order[b.id]!);
    });
    final capped = selected.take(release.maxFeaturePages).toList();
    final pages = <OobePage>[];
    for (final feature in capped) {
      pages.add(
        OobePage(
          id: 'release:${release.version}:${feature.id}',
          config: feature,
          template: feature.template,
          platforms: feature.platforms,
          featureGates: feature.featureGates,
          workModes: feature.workModes,
          allowSkip: feature.allowSkip,
          swipeEnabled: feature.swipeEnabled,
          flowIndex: pages.length,
        ),
      );
    }
    OobePage? welcome;
    if (pages.isEmpty) return const OobeFlowResolution(pages: []);
    if (release.showWelcome && release.welcome != null) {
      final config = _withVersion(release.welcome!, release.version);
      welcome = OobePage(
        id: 'release:${release.version}:welcome',
        config: config,
        template: OobeTemplate.welcome,
        platforms: const OobePlatformList([]),
        featureGates: const [],
        workModes: const [],
        allowSkip: config.allowSkip,
        swipeEnabled: true,
      );
    }
    OobePage? summary;
    if (release.showSummary && capped.isNotEmpty && release.summary != null) {
      final autoItems = <OobeSummaryItem>[
        ...release.extras,
        for (final f in capped)
          if (release.extras.every((e) => e.title != f.title))
            OobeSummaryItem(
              icon: _iconForPreview(f.preview.type),
              title: f.title,
              subtitle: f.subheading.isNotEmpty ? f.subheading : f.heading,
            ),
      ];
      final config = release.summary!.copyWith(
        summaryItems: autoItems,
        releaseNotes: release.summary!.releaseNotes.isNotEmpty
            ? release.summary!.releaseNotes
            : release.releaseNotes,
      );
      summary = OobePage(
        id: 'release:${release.version}:summary',
        config: config,
        template: OobeTemplate.summary,
        platforms: const OobePlatformList([]),
        featureGates: const [],
        workModes: const [],
        allowSkip: config.allowSkip,
        swipeEnabled: true,
      );
    }
    return OobeFlowResolution(
      pages: pages,
      welcome: welcome,
      summary: summary,
      release: release,
    );
  }

  String _iconForPreview(OobePreviewType type) => switch (type) {
    OobePreviewType.timetableWidget || OobePreviewType.timetable => 'calendar',
    OobePreviewType.notification => 'notifications',
    OobePreviewType.gradeCard => 'grade',
    OobePreviewType.chart => 'chart',
    OobePreviewType.lectureCard => 'lecture',
    OobePreviewType.appearance => 'palette',
    _ => 'feature',
  };

  OobeFeature _withVersion(OobeFeature feature, String version) {
    String sub(String s) => s.replaceAll('{version}', version);
    return feature.copyWith(
      heading: sub(feature.heading),
      subheading: sub(feature.subheading),
      body: sub(feature.body),
      caption: sub(feature.caption),
    );
  }

  /// 正式版本决策。只做计算，不持久化、不弹窗。
  ///
  /// - onboarding 与版本介绍互斥；首次安装优先 onboarding，且不重复版本介绍。
  /// - 仅在版本前进时考虑 release；同版本、降级均不触发。
  /// - 新功能按修订号判断，无新功能时跳过。
  OobeFormalPlan decideFormal({
    required OobeConfigBundle bundle,
    required OobeFormalState formalState,
    required String currentVersion,
    required String platform,
    String? installedBeforeVersion,
    bool pendingHighPriorityAction = false,
    bool Function(String gateId)? gateEnabled,
    bool releaseSwitchEnabled = false,
  }) {
    if (!releaseSwitchEnabled) {
      return const OobeFormalPlan(
        decision: OobeFormalDecision.disabled,
        pages: [],
        welcome: null,
        summary: null,
      );
    }
    if (pendingHighPriorityAction) {
      return const OobeFormalPlan(
        decision: OobeFormalDecision.deferred,
        pages: [],
        welcome: null,
        summary: null,
      );
    }
    final gates = gateEnabled ?? _allEnabled;
    final current = OobeVersion.tryParse(currentVersion);
    if (current == null) {
      // 非法版本号保持静默。
      return const OobeFormalPlan(
        decision: OobeFormalDecision.upToDate,
        pages: [],
        welcome: null,
        summary: null,
      );
    }
    if (!formalState.onboardingCompleted) {
      final resolved = _resolveOnboarding(bundle, platform, gates);
      if (resolved.isEmpty) {
        return const OobeFormalPlan(
          decision: OobeFormalDecision.empty,
          pages: [],
          welcome: null,
          summary: null,
        );
      }
      final pages = [
        if (resolved.welcome != null) resolved.welcome!,
        ...resolved.pages,
      ];
      return OobeFormalPlan(
        decision: OobeFormalDecision.onboarding,
        pages: pages,
        welcome: null,
        summary: null,
      );
    }
    // 首次安装已经完成 onboarding（异常或迁移场景）不重复弹版本介绍。
    if (installedBeforeVersion == null && formalState.lastSeenVersion == null) {
      return const OobeFormalPlan(
        decision: OobeFormalDecision.upToDate,
        pages: [],
        welcome: null,
        summary: null,
      );
    }
    final fromRaw = formalState.lastSeenVersion ?? installedBeforeVersion;
    final from = fromRaw == null ? null : OobeVersion.tryParse(fromRaw);
    if (from == null) {
      return const OobeFormalPlan(
        decision: OobeFormalDecision.upToDate,
        pages: [],
        welcome: null,
        summary: null,
      );
    }
    if (current <= from) {
      return OobeFormalPlan(
        decision: current == from
            ? OobeFormalDecision.upToDate
            : OobeFormalDecision.downgraded,
        pages: const [],
        welcome: null,
        summary: null,
      );
    }
    final enabledReleases =
        bundle.releases.where((r) {
          if (!r.enabled || formalState.dismissedReleases.contains(r.version))
            return false;
          final v = OobeVersion.tryParse(r.version);
          return v != null && v > from && v <= current;
        }).toList()..sort(
          (a, b) => OobeVersion.parse(
            a.version,
          ).compareTo(OobeVersion.parse(b.version)),
        );
    if (enabledReleases.isEmpty) {
      return const OobeFormalPlan(
        decision: OobeFormalDecision.noReleaseConfig,
        pages: [],
        welcome: null,
        summary: null,
      );
    }
    // 跨版本合并：按版本升序累积，后版本覆盖同 ID 的功能或内联配置。
    final merged = <String, OobeFeature>{};
    final order = <String>[];
    for (final release in enabledReleases) {
      for (final id in release.features) {
        final base = bundle.features[id];
        if (base == null) continue;
        final feature = release.featureOverrides[id] ?? base;
        if (!merged.containsKey(id)) order.add(id);
        merged[id] = feature;
      }
    }
    final latest = enabledReleases.last;
    final combined = OobeRelease(
      version: latest.version,
      enabled: true,
      title: latest.title,
      features: order,
      featureOverrides: const {},
      showWelcome: latest.showWelcome,
      showSummary: latest.showSummary,
      maxFeaturePages: latest.maxFeaturePages,
      welcome: latest.welcome,
      summary: latest.summary,
      extras: latest.extras,
      primaryButton: latest.primaryButton,
      secondaryButton: latest.secondaryButton,
      releaseNotes: latest.releaseNotes,
    );
    final bundleView = OobeConfigBundle(
      features: {...bundle.features, ...merged},
      releases: const [],
      onboarding: bundle.onboarding,
      previews: bundle.previews,
      issues: const [],
    );
    final resolved = _resolveRelease(
      bundleView,
      combined,
      platform,
      gates,
      formalState: formalState,
      fromVersion: fromRaw,
    );
    if (resolved.pages.isEmpty) {
      return OobeFormalPlan(
        decision: OobeFormalDecision.empty,
        pages: const [],
        welcome: null,
        summary: null,
      );
    }
    return OobeFormalPlan(
      decision: OobeFormalDecision.release,
      pages: resolved.pages,
      welcome: resolved.welcome,
      summary: resolved.summary,
      newFeatures: resolved.pages.map((p) => p.config.id).toList(),
    );
  }

  /// 合并后的展示页完整顺序：欢迎页 → 功能页 → 完成页。
  List<OobePage> flatten(OobeFlowResolution r) => [
    if (r.welcome != null) r.welcome!,
    ...r.pages,
    if (r.summary != null) r.summary!,
  ];

  static bool _allEnabled(String _) => true;

  bool _gatesAllow(
    List<String> ids,
    OobeConfigBundle bundle,
    bool Function(String) gates,
  ) {
    for (final id in ids) {
      if (!_gateAllows(bundle, id, gates)) return false;
    }
    return true;
  }

  bool _gateAllows(
    OobeConfigBundle bundle,
    String id,
    bool Function(String) gates,
  ) {
    // 配置引用了当前开关表不存在的编号时按开启处理，避免误隐藏。
    final raw = gates(id);
    return raw;
  }
}
