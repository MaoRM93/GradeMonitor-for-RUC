import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/oobe_models.dart';
import 'oobe_version.dart';

/// 配置来源抽象，便于未来在不改变解析器的前提下接入远程覆盖。
abstract class OobeConfigSource {
  Future<String?> loadText(String fileName);
}

/// 打包在应用内的资源配置。
class OobeAssetConfigSource implements OobeConfigSource {
  const OobeAssetConfigSource({this.prefix = 'assets/oobe/'});
  final String prefix;

  @override
  Future<String?> loadText(String fileName) async {
    try {
      return await rootBundle.loadString('$prefix$fileName');
    } catch (_) {
      return null;
    }
  }
}

/// 用于测试的内存配置源。
class OobeMemoryConfigSource implements OobeConfigSource {
  OobeMemoryConfigSource(this.files);
  final Map<String, String> files;

  @override
  Future<String?> loadText(String fileName) async => files[fileName];
}

/// 本地 JSON 配置加载、校验与规范化。
///
/// 原则：单项异常只记录 issue 并跳过该项，不抛出、不阻止应用启动。
class OobeConfigRepository {
  OobeConfigRepository({OobeConfigSource? source})
    : _source = source ?? const OobeAssetConfigSource();

  final OobeConfigSource _source;
  static const int supportedSchemaVersion = 1;
  static const int maxLongTextLength = 400;
  static const Set<String> _knownPlatforms = {
    'android',
    'macos',
    'windows',
    'ios',
    'linux',
  };

  OobeConfigBundle? _cache;

  Future<OobeConfigBundle> load({bool force = false}) async {
    if (_cache != null && !force) return _cache!;
    final issues = <String>[];
    final featuresRaw = await _readObject('features.json', issues, 'features');
    final previewsRaw = await _readObject('previews.json', issues, 'previews');
    final releasesRaw = await _readObject('releases.json', issues, 'releases');
    final onboardingRaw = await _readObject(
      'onboarding.json',
      issues,
      'onboarding',
    );

    final previews = _parsePreviews(previewsRaw, issues);
    final features = _parseFeatures(featuresRaw?['features'], previews, issues);
    final releases = _parseReleases(
      releasesRaw?['releases'],
      features,
      previews,
      issues,
    );
    final onboarding = _parseOnboarding(
      onboardingRaw?['pages'],
      onboardingRaw?['stepConfigs'],
      features,
      previews,
      issues,
    );

    final bundle = OobeConfigBundle(
      features: features,
      releases: releases,
      onboarding: onboarding,
      previews: previews,
      issues: issues,
      ui: {
        for (final entry
            in (previewsRaw?['ui'] is Map
                    ? previewsRaw!['ui'] as Map
                    : const {})
                .entries)
          if (entry.key is String &&
              entry.value is String &&
              (entry.value as String).length <= maxLongTextLength)
            entry.key as String: entry.value as String,
      },
    );
    _cache = bundle;
    return bundle;
  }

  Future<Map<String, dynamic>?> _readObject(
    String fileName,
    List<String> issues,
    String label,
  ) async {
    String? text;
    try {
      text = await _source.loadText(fileName);
    } catch (_) {
      text = null;
    }
    if (text == null || text.trim().isEmpty) {
      issues.add('$label: 文件缺失');
      return null;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      issues.add('$label: JSON 损坏');
      return null;
    }
    if (decoded is! Map) {
      issues.add('$label: 顶层不是对象');
      return null;
    }
    final map = Map<String, dynamic>.from(decoded);
    final schema = map['schemaVersion'];
    if (schema is! int || schema != supportedSchemaVersion) {
      issues.add('$label: 不支持的 schemaVersion');
      return null;
    }
    return map;
  }

  Map<String, OobePreviewSpec> _parsePreviews(
    Map<String, dynamic>? raw,
    List<String> issues,
  ) {
    final result = <String, OobePreviewSpec>{};
    if (raw == null) return result;
    final map = raw['previews'];
    if (map is! Map) return result;
    map.forEach((key, value) {
      if (value is! Map) return;
      final type = parsePreviewType(value['type']);
      if (type == null) {
        issues.add('previews: $key 未知预览类型');
        return;
      }
      final data = _stringKeyed(value);
      final ref = (data['ref'] is String ? data['ref'] as String : null);
      final referenced = ref == null ? null : result[ref];
      if (ref != null && referenced == null && type != OobePreviewType.none) {
        issues.add('previews: $key 引用 $ref 不存在');
      }
      result[key.toString()] = OobePreviewSpec(
        type: referenced?.type ?? type,
        ref: ref,
        data: {...?referenced?.data, ...data},
      );
    });
    return result;
  }

  Map<String, OobeFeature> _parseFeatures(
    Object? list,
    Map<String, OobePreviewSpec> previews,
    List<String> issues,
  ) {
    final result = <String, OobeFeature>{};
    if (list is! List) return result;
    for (final raw in list) {
      if (raw is! Map) continue;
      final map = _stringKeyed(raw);
      final id = map['id'];
      if (id is! String || id.isEmpty) {
        issues.add('features: 缺少 id');
        continue;
      }
      if (result.containsKey(id)) {
        issues.add('features: 重复 ID $id');
        continue;
      }
      final feature = parseFeature(
        map,
        previews,
        issues,
        source: 'features/$id',
      );
      if (feature != null) result[id] = feature;
    }
    return result;
  }

  /// 解析单个功能条目，供 features.json 与 releases.json 内联覆盖共用。
  OobeFeature? parseFeature(
    Map<String, dynamic> map,
    Map<String, OobePreviewSpec> previews,
    List<String> issues, {
    required String source,
    String idOverride = '',
    int revisionOverride = 0,
    int priorityOverride = -1,
  }) {
    final id = idOverride.isNotEmpty
        ? idOverride
        : ((map['id'] is String ? map['id'] as String : null) ?? '');
    if (id.isEmpty) {
      issues.add('$source: 缺少 id');
      return null;
    }
    final template = parseTemplate(map['template']);
    if (template == null) {
      issues.add('$source: 未注册模板');
      return null;
    }
    String text(String key) {
      final value = map[key];
      return value is String ? _cleanText(value) : '';
    }

    final title = text('title');
    if (title.isEmpty && template != OobeTemplate.interactive) {
      // 标题缺失时仍可展示，但记录异常便于排查。
      issues.add('$source: 缺少 title');
    }
    final previewRaw = map['preview'];
    OobePreviewSpec preview = const OobePreviewSpec(type: OobePreviewType.none);
    if (previewRaw is Map) {
      final ref = (previewRaw['ref'] is String
          ? previewRaw['ref'] as String
          : null);
      final referenced = ref == null ? null : previews[ref];
      final rawType = previewRaw['type'];
      final type = rawType == null && referenced != null
          ? referenced.type
          : parsePreviewType(rawType);
      if (type == null) {
        issues.add('$source: 未注册预览类型，回退为 icon');
        preview = const OobePreviewSpec(
          type: OobePreviewType.icon,
          data: {'icon': 'feature'},
        );
      } else {
        if (ref != null && referenced == null)
          issues.add('$source: 预览引用 $ref 不存在');
        preview = OobePreviewSpec(
          type: referenced?.type ?? type,
          ref: ref,
          data: {...?referenced?.data, ..._stringKeyed(previewRaw)},
        );
      }
    } else if (previewRaw != null && previewRaw is! String) {
      issues.add('$source: preview 类型错误');
    }
    final controlsRaw = map['controls'];
    final controls = <OobeControlSpec>[];
    if (controlsRaw is List) {
      for (final c in controlsRaw) {
        final parsed = OobeControlSpec.tryParse(c);
        if (parsed == null) {
          issues.add('$source: 控件配置无效已跳过');
        } else {
          controls.add(parsed);
        }
      }
    }
    final primary = OobeButton.tryParse(map['primaryButton']);
    if (map['primaryButton'] != null && primary == null)
      issues.add('$source: 主按钮动作无效');
    final secondary = OobeButton.tryParse(map['secondaryButton']);
    if (map['secondaryButton'] != null && secondary == null)
      issues.add('$source: 次按钮动作无效');
    final platforms = _parsePlatforms(map['platforms'], issues, source);
    final gates = _parseStringList(map['featureGates'], issues, source);
    final workModes = _parseStringList(map['workModes'], issues, source);
    final revisionRaw = revisionOverride > 0
        ? revisionOverride
        : map['revision'];
    final revision = revisionRaw is int && revisionRaw > 0 ? revisionRaw : 1;
    final priorityRaw = map['priority'];
    final priority = priorityOverride >= 0
        ? priorityOverride
        : (priorityRaw is int ? priorityRaw : 0);
    final summaryItems = <OobeSummaryItem>[];
    final extras = map['extras'];
    if (extras is List) {
      for (final e in extras) {
        final parsed = OobeSummaryItem.tryParse(e);
        if (parsed != null) summaryItems.add(parsed);
      }
    }
    return OobeFeature(
      id: id,
      revision: revision,
      template: template,
      title: title,
      heading: text('heading'),
      subheading: text('subheading'),
      body: text('body'),
      caption: text('caption'),
      preview: preview,
      controls: controls,
      primaryButton: primary,
      secondaryButton: secondary,
      platforms: platforms,
      featureGates: gates,
      workModes: workModes,
      priority: priority,
      enabled: map['enabled'] is bool ? map['enabled'] as bool : true,
      visibility: text('visibility').isEmpty ? 'public' : text('visibility'),
      accessibilityLabel: text('accessibilityLabel'),
      allowSkip: map['allowSkip'] is bool ? map['allowSkip'] as bool : true,
      swipeEnabled: map['swipeEnabled'] is bool
          ? map['swipeEnabled'] as bool
          : true,
      summaryItems: summaryItems,
      releaseNotes: text('releaseNotes'),
    );
  }

  List<OobeRelease> _parseReleases(
    Object? list,
    Map<String, OobeFeature> features,
    Map<String, OobePreviewSpec> previews,
    List<String> issues,
  ) {
    final result = <OobeRelease>[];
    if (list is! List) return result;
    for (final raw in list) {
      if (raw is! Map) continue;
      final map = _stringKeyed(raw);
      final versionRaw = map['version'];
      final version = versionRaw is String
          ? OobeVersion.tryParse(versionRaw)
          : null;
      if (version == null) {
        issues.add('releases: 无效版本号已被跳过');
        continue;
      }
      final ids = _parseStringList(
        map['features'],
        issues,
        'releases/${version.raw}',
      );
      final validIds = <String>[];
      for (final id in ids) {
        if (features.containsKey(id)) {
          validIds.add(id);
        } else {
          issues.add('releases/${version.raw}: 引用了不存在的功能 $id');
        }
      }
      final overridesRaw = map['featureOverrides'];
      final overrides = <String, OobeFeature>{};
      final idsSeen = <String>{};
      // 同一发布内的重复引用只计一次，保留声明顺序。
      validIds.removeWhere((id) => !idsSeen.add(id));
      if (overridesRaw is Map) {
        overridesRaw.forEach((id, value) {
          if (value is! Map) return;
          final base = features[id.toString()];
          final parsed = parseFeature(
            {
              'template': base?.template.name,
              'title': base?.title,
              ..._stringKeyed(value),
            },
            previews,
            issues,
            source: 'releases/${version.raw}/$id',
            idOverride: id.toString(),
            revisionOverride: base?.revision ?? 1,
            priorityOverride: base?.priority ?? 0,
          );
          if (parsed != null && base != null) {
            // 内联优先；未覆盖的模板、平台、偏好等继承基础功能库。
            overrides[id.toString()] = OobeFeature(
              id: base.id,
              revision: base.revision,
              template:
                  value.containsKey('template') || value.containsKey('controls')
                  ? parsed.template
                  : base.template,
              title: parsed.title.isNotEmpty ? parsed.title : base.title,
              heading: parsed.heading.isNotEmpty
                  ? parsed.heading
                  : base.heading,
              subheading: parsed.subheading.isNotEmpty
                  ? parsed.subheading
                  : base.subheading,
              body: value.containsKey('body') ? parsed.body : base.body,
              caption: parsed.caption.isNotEmpty
                  ? parsed.caption
                  : base.caption,
              preview: parsed.preview.type != OobePreviewType.none
                  ? parsed.preview
                  : base.preview,
              controls: parsed.controls.isNotEmpty
                  ? parsed.controls
                  : base.controls,
              primaryButton: parsed.primaryButton ?? base.primaryButton,
              secondaryButton: parsed.secondaryButton ?? base.secondaryButton,
              platforms: parsed.platforms.isEmpty
                  ? base.platforms
                  : parsed.platforms,
              featureGates: parsed.featureGates.isEmpty
                  ? base.featureGates
                  : parsed.featureGates,
              workModes: parsed.workModes.isEmpty
                  ? base.workModes
                  : parsed.workModes,
              priority: base.priority,
              enabled: base.enabled && parsed.enabled,
              visibility: value['visibility'] is String
                  ? parsed.visibility
                  : base.visibility,
              accessibilityLabel: parsed.accessibilityLabel.isNotEmpty
                  ? parsed.accessibilityLabel
                  : base.accessibilityLabel,
              allowSkip: value['allowSkip'] is bool
                  ? parsed.allowSkip
                  : base.allowSkip,
              swipeEnabled: value['swipeEnabled'] is bool
                  ? parsed.swipeEnabled
                  : base.swipeEnabled,
              summaryItems: parsed.summaryItems.isNotEmpty
                  ? parsed.summaryItems
                  : base.summaryItems,
              releaseNotes: parsed.releaseNotes.isNotEmpty
                  ? parsed.releaseNotes
                  : base.releaseNotes,
            );
          }
        });
      }
      final welcomeRaw = map['welcome'];
      final summaryRaw = map['summary'];
      final maxRaw = map['maxFeaturePages'];
      final maxPages = maxRaw is int && maxRaw > 0 ? maxRaw : 1000;
      final summary = summaryRaw is Map
          ? _featureFromMap(
              summaryRaw,
              OobeTemplate.summary,
              version.raw,
              'summary',
              issues,
              previews: previews,
            )
          : null;
      final extrasRaw = summaryRaw is Map ? summaryRaw['extras'] : null;
      final extras = <OobeSummaryItem>[];
      if (extrasRaw is List) {
        for (final e in extrasRaw) {
          final parsed = OobeSummaryItem.tryParse(e);
          if (parsed != null) extras.add(parsed);
        }
      }
      result.add(
        OobeRelease(
          version: version.raw,
          enabled: map['enabled'] is bool ? map['enabled'] as bool : true,
          title: map['title'] is String ? (map['title'] as String) : '新版本介绍',
          features: validIds,
          featureOverrides: overrides,
          showWelcome: map['showWelcome'] is bool
              ? map['showWelcome'] as bool
              : true,
          showSummary: map['showSummary'] is bool
              ? map['showSummary'] as bool
              : true,
          maxFeaturePages: maxPages,
          welcome: welcomeRaw is Map
              ? _featureFromMap(
                  welcomeRaw,
                  OobeTemplate.welcome,
                  version.raw,
                  'welcome',
                  issues,
                  previews: previews,
                )
              : (summaryRaw is Map
                    ? _featureFromMap(
                        summaryRaw,
                        OobeTemplate.welcome,
                        version.raw,
                        'welcome',
                        issues,
                        previews: previews,
                      )
                    : null),
          summary: summary,
          extras: extras,
          primaryButton: summary?.primaryButton,
          secondaryButton: summary?.secondaryButton,
          releaseNotes:
              summary?.releaseNotes ??
              (summaryRaw is Map && summaryRaw['releaseNotes'] is String
                  ? summaryRaw['releaseNotes'] as String
                  : ''),
        ),
      );
    }
    result.sort(
      (a, b) =>
          OobeVersion.parse(a.version).compareTo(OobeVersion.parse(b.version)),
    );
    return result;
  }

  OobeFeature? _featureFromMap(
    Map raw,
    OobeTemplate template,
    String releaseVersion,
    String kind,
    List<String> issues, {
    Map<String, OobePreviewSpec> previews = const {},
  }) {
    final map = _stringKeyed(raw)..['template'] = template.name;
    final id = map['id'] is String && (map['id'] as String).isNotEmpty
        ? map['id'] as String
        : '${template.name}_$releaseVersion';
    final feature = parseFeature(
      map,
      previews,
      issues,
      source: 'releases/$releaseVersion/$kind',
      idOverride: id,
    );
    if (feature != null && template == OobeTemplate.welcome) {
      return feature.copyWith(
        title: map['pageTitle'] is String
            ? map['pageTitle'] as String
            : feature.title,
        primaryButton:
            feature.primaryButton ??
            const OobeButton(label: '继续', action: OobeActionId.next),
      );
    }
    return feature;
  }

  OobeOnboardingConfig _parseOnboarding(
    Object? pagesRaw,
    Object? configsRaw,
    Map<String, OobeFeature> features,
    Map<String, OobePreviewSpec> previews,
    List<String> issues,
  ) {
    final steps = <OobeOnboardingStep>[];
    if (pagesRaw is! List) return const OobeOnboardingConfig(steps: []);
    final configs = configsRaw is Map
        ? _stringKeyed(configsRaw)
        : const <String, dynamic>{};
    for (final entry in pagesRaw) {
      if (entry is String) {
        final feature = features[entry];
        if (!configs.containsKey(entry) && feature != null) {
          steps.add(
            OobeOnboardingStep(
              id: entry,
              config: feature,
              platforms: feature.platforms,
              workModes: feature.workModes,
              featureGates: feature.featureGates,
              enabled: feature.enabled,
              allowSkip: feature.allowSkip,
              swipeEnabled: feature.swipeEnabled,
            ),
          );
        } else if (entry == 'welcome') {
          final raw = configs['welcome'];
          final config = raw is Map
              ? _featureFromMap(
                  raw,
                  OobeTemplate.welcome,
                  'onboarding',
                  'welcome',
                  issues,
                  previews: previews,
                )
              : null;
          steps.add(
            OobeOnboardingStep(
              id: entry,
              config: config,
              platforms: config?.platforms ?? const OobePlatformList([]),
              workModes: config?.workModes ?? const [],
              featureGates: config?.featureGates ?? const [],
              enabled: config?.enabled ?? false,
              allowSkip: config?.allowSkip ?? true,
              swipeEnabled: config?.swipeEnabled ?? true,
            ),
          );
        } else {
          final raw = configs[entry];
          if (raw is! Map) {
            issues.add('onboarding: 页面 $entry 未注册或缺少配置');
            continue;
          }
          final map = _stringKeyed(raw);
          final template = parseTemplate(map['template']);
          OobeFeature? config;
          if (template == null) {
            issues.add('onboarding: 页面 $entry 未注册模板');
            continue;
          } else if (template == OobeTemplate.business) {
            // 业务页面使用内置业务适配器，文案来自配置，预览引用仍来自 previews.json。
            final previewRaw = map['preview'];
            config = _featureFromMap(
              map,
              OobeTemplate.business,
              'onboarding',
              entry,
              issues,
              previews: previews,
            );
            final ref = previewRaw is Map ? previewRaw['ref'] : null;
            final referenced = ref is String ? previews[ref] : null;
            if (referenced != null) {
              config = config?.copyWith(
                preview: OobePreviewSpec(
                  type: referenced.type,
                  ref: ref as String,
                  data: {
                    ...referenced.data,
                    ...previewRaw as Map<String, dynamic>,
                  },
                ),
              );
            }
          } else {
            config = parseFeature(
              map,
              previews,
              issues,
              source: 'onboarding/$entry',
              idOverride: entry,
            );
          }
          if (config == null) continue;
          steps.add(
            OobeOnboardingStep(
              id: entry,
              config: config,
              platforms: _parsePlatforms(
                map['platforms'],
                issues,
                'onboarding/$entry',
              ),
              workModes: _parseStringList(
                map['workModes'],
                issues,
                'onboarding/$entry',
              ),
              featureGates: _parseStringList(
                map['featureGates'],
                issues,
                'onboarding/$entry',
              ),
              enabled: map['enabled'] is bool ? map['enabled'] as bool : true,
              allowSkip: config.allowSkip,
              swipeEnabled: config.swipeEnabled,
            ),
          );
        }
      }
    }
    return OobeOnboardingConfig(steps: steps);
  }

  OobePlatformList _parsePlatforms(
    Object? raw,
    List<String> issues,
    String source,
  ) {
    if (raw == null) return const OobePlatformList([]);
    if (raw is! List) {
      issues.add('$source: platforms 类型错误');
      return const OobePlatformList(['invalid']);
    }
    final values = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      if (_knownPlatforms.contains(item) || item == '*') {
        values.add(item);
      } else {
        issues.add('$source: 未知平台 $item 已忽略');
      }
    }
    return OobePlatformList(
      raw.isNotEmpty && values.isEmpty ? ['invalid'] : values,
    );
  }

  List<String> _parseStringList(
    Object? raw,
    List<String> issues,
    String source,
  ) {
    if (raw == null) return const [];
    if (raw is! List) {
      issues.add('$source: 列表字段类型错误');
      return const [];
    }
    return [
      for (final item in raw)
        if (item is String) item,
    ];
  }

  Map<String, dynamic> _stringKeyed(Map raw) => {
    for (final e in raw.entries) e.key.toString(): e.value,
  };

  String _cleanText(String value) {
    final trimmed = value.trim();
    return trimmed.length > maxLongTextLength
        ? trimmed.substring(0, maxLongTextLength)
        : trimmed;
  }
}
