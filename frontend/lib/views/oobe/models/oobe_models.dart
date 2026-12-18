import 'package:flutter/foundation.dart';

/// 一次 OOBE 展示的业务模式。
enum OobeMode { onboarding, release, allFeatures }

enum OobeTemplate { welcome, feature, interactive, summary, business }

enum OobePreviewType {
  appIcon,
  notification,
  timetable,
  timetableWidget,
  gradeCard,
  chart,
  lectureCard,
  appearance,
  icon,
  image,
  settings,
  featureGrid,
  none,
}

enum OobeActionId {
  next,
  previous,
  skip,
  finish,
  close,
  openFeature,
  openSettings,
  openReleaseNotes,
  selectTheme,
  setWorkMode,
  enableReminder,
  addWidget,
  requestNotificationPermission,
  requestBackgroundPermission,
}

OobeTemplate? parseTemplate(Object? raw) => switch (raw) {
  'welcome' => OobeTemplate.welcome,
  'feature' => OobeTemplate.feature,
  'interactive' => OobeTemplate.interactive,
  'summary' => OobeTemplate.summary,
  'business' => OobeTemplate.business,
  _ => null,
};

OobePreviewType? parsePreviewType(Object? raw) => switch (raw) {
  'app_icon' => OobePreviewType.appIcon,
  'notification' => OobePreviewType.notification,
  'timetable' => OobePreviewType.timetable,
  'timetable_widget' => OobePreviewType.timetableWidget,
  'grade_card' => OobePreviewType.gradeCard,
  'chart' => OobePreviewType.chart,
  'lecture_card' => OobePreviewType.lectureCard,
  'appearance' => OobePreviewType.appearance,
  'icon' => OobePreviewType.icon,
  'image' => OobePreviewType.image,
  'settings' => OobePreviewType.settings,
  'feature_grid' => OobePreviewType.featureGrid,
  'none' => OobePreviewType.none,
  _ => null,
};

OobeActionId? parseAction(Object? raw) => switch (raw) {
  'next' => OobeActionId.next,
  'previous' => OobeActionId.previous,
  'skip' => OobeActionId.skip,
  'finish' => OobeActionId.finish,
  'close' => OobeActionId.close,
  'open_feature' => OobeActionId.openFeature,
  'open_settings' => OobeActionId.openSettings,
  'open_release_notes' => OobeActionId.openReleaseNotes,
  'select_theme' => OobeActionId.selectTheme,
  'set_work_mode' => OobeActionId.setWorkMode,
  'enable_reminder' => OobeActionId.enableReminder,
  'add_widget' => OobeActionId.addWidget,
  'request_notification_permission' =>
    OobeActionId.requestNotificationPermission,
  'request_background_permission' => OobeActionId.requestBackgroundPermission,
  _ => null,
};

/// JSON 按钮声明。
@immutable
class OobeButton {
  const OobeButton({required this.label, required this.action});
  final String label;
  final OobeActionId action;

  static OobeButton? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final label = raw['label'];
    final action = parseAction(raw['action']);
    if (label is! String || label.trim().isEmpty || action == null) return null;
    return OobeButton(label: label.trim(), action: action);
  }
}

/// 预览描述：type + 可选引用与内联数据。
@immutable
class OobePreviewSpec {
  const OobePreviewSpec({required this.type, this.ref, this.data = const {}});
  final OobePreviewType type;
  final String? ref;
  final Map<String, dynamic> data;
}

@immutable
class OobePlatformList {
  const OobePlatformList(this.values);
  final List<String> values;
  bool get isEmpty => values.isEmpty;
  bool allows(String platform) =>
      isEmpty || values.contains('*') || values.contains(platform);
}

@immutable
class OobeControlSpec {
  const OobeControlSpec({
    required this.type,
    required this.key,
    required this.label,
    this.defaultValue,
    this.options = const [],
    this.min,
    this.max,
    this.presets = const [],
    this.grantLabel,
  });
  final String type;
  final String key;
  final String label;
  final Object? defaultValue;
  final List<OobeControlOption> options;
  final int? min;
  final int? max;
  final List<OobeControlOption> presets;
  final String? grantLabel;

  Map<String, dynamic> toJson() => {
    'type': type,
    'key': key,
    'label': label,
    if (defaultValue != null) 'defaultValue': defaultValue,
    'options': [
      for (final o in options) {'value': o.value, 'label': o.label},
    ],
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    if (presets.isNotEmpty)
      'presets': [
        for (final o in presets) {'value': o.value, 'label': o.label},
      ],
    if (grantLabel != null) 'grantLabel': grantLabel,
  };

  static OobeControlSpec? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['type'];
    final key = raw['key'];
    final label = raw['label'];
    if (type is! String ||
        !const {
          'switch',
          'radio',
          'multi',
          'segmented',
          'color',
          'time',
          'minutes_input',
          'permission',
          'business_control',
        }.contains(type))
      return null;
    if (key is! String || key.isEmpty || label is! String || label.isEmpty)
      return null;
    List<OobeControlOption> parseOptions(Object? list) {
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map &&
              (item['value'] is String || item['value'] is int) &&
              item['label'] is String)
            OobeControlOption(
              value: item['value'].toString(),
              label: item['label'] as String,
            ),
      ];
    }

    int? parseInt(Object? v) => v is int
        ? v
        : (v is num && v.isFinite && v == v.toInt() ? v.toInt() : null);
    final min = parseInt(raw['min']);
    final max = parseInt(raw['max']);
    final normalizedType = type;
    if ((normalizedType == 'minutes_input') &&
        (min == null || max == null || min < 0 || max > 1440 || min > max))
      return null;
    return OobeControlSpec(
      type: normalizedType,
      key: key,
      label: label,
      defaultValue: raw['defaultValue'],
      options: parseOptions(raw['options']),
      min: min,
      max: max,
      presets: parseOptions(raw['presets']),
      grantLabel: raw['grantLabel'] is String
          ? raw['grantLabel'] as String
          : null,
    );
  }
}

@immutable
class OobeControlOption {
  const OobeControlOption({required this.value, required this.label});
  final String value;
  final String label;
}

@immutable
class OobeSummaryItem {
  const OobeSummaryItem({
    required this.icon,
    required this.title,
    required this.subtitle,
  });
  final String icon;
  final String title;
  final String subtitle;
  static OobeSummaryItem? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final title = raw['title'];
    if (title is! String || title.isEmpty) return null;
    return OobeSummaryItem(
      icon: raw['icon'] is String ? raw['icon'] as String : 'feature',
      title: title,
      subtitle: raw['subtitle'] is String ? raw['subtitle'] as String : '',
    );
  }
}

/// 功能介绍库条目（features.json）。
@immutable
class OobeFeature {
  const OobeFeature({
    required this.id,
    required this.revision,
    required this.template,
    required this.title,
    required this.heading,
    required this.subheading,
    required this.body,
    required this.caption,
    required this.preview,
    required this.controls,
    required this.primaryButton,
    required this.secondaryButton,
    required this.platforms,
    required this.featureGates,
    required this.workModes,
    required this.priority,
    required this.enabled,
    required this.visibility,
    required this.accessibilityLabel,
    required this.allowSkip,
    required this.swipeEnabled,
    required this.summaryItems,
    required this.releaseNotes,
  });

  final String id;
  final int revision;
  final OobeTemplate template;
  final String title;
  final String heading;
  final String subheading;
  final String body;
  final String caption;
  final OobePreviewSpec preview;
  final List<OobeControlSpec> controls;
  final OobeButton? primaryButton;
  final OobeButton? secondaryButton;
  final OobePlatformList platforms;
  final List<String> featureGates;
  final List<String> workModes;
  final int priority;
  final bool enabled;
  final String visibility;
  final String accessibilityLabel;
  final bool allowSkip;
  final bool swipeEnabled;
  final List<OobeSummaryItem> summaryItems;
  final String releaseNotes;

  OobeFeature copyWith({
    OobeTemplate? template,
    String? title,
    String? heading,
    String? subheading,
    String? body,
    String? caption,
    OobePreviewSpec? preview,
    List<OobeControlSpec>? controls,
    OobeButton? primaryButton,
    OobeButton? secondaryButton,
    bool clearSecondary = false,
    List<OobeSummaryItem>? summaryItems,
    bool? allowSkip,
    bool? swipeEnabled,
    String? accessibilityLabel,
    OobePlatformList? platforms,
    List<String>? featureGates,
    List<String>? workModes,
    bool? enabled,
    String? visibility,
    int? priority,
    String? releaseNotes,
  }) => OobeFeature(
    id: id,
    revision: revision,
    template: template ?? this.template,
    title: title ?? this.title,
    heading: heading ?? this.heading,
    subheading: subheading ?? this.subheading,
    body: body ?? this.body,
    caption: caption ?? this.caption,
    preview: preview ?? this.preview,
    controls: controls ?? this.controls,
    primaryButton: primaryButton ?? this.primaryButton,
    secondaryButton: clearSecondary
        ? secondaryButton
        : (secondaryButton ?? this.secondaryButton),
    platforms: platforms ?? this.platforms,
    featureGates: featureGates ?? this.featureGates,
    workModes: workModes ?? this.workModes,
    priority: priority ?? this.priority,
    enabled: enabled ?? this.enabled,
    visibility: visibility ?? this.visibility,
    accessibilityLabel: accessibilityLabel ?? this.accessibilityLabel,
    allowSkip: allowSkip ?? this.allowSkip,
    swipeEnabled: swipeEnabled ?? this.swipeEnabled,
    summaryItems: summaryItems ?? this.summaryItems,
    releaseNotes: releaseNotes ?? this.releaseNotes,
  );
}

/// 版本发布条目（releases.json）。
@immutable
class OobeRelease {
  const OobeRelease({
    required this.version,
    required this.enabled,
    required this.title,
    required this.features,
    required this.featureOverrides,
    required this.showWelcome,
    required this.showSummary,
    required this.maxFeaturePages,
    required this.welcome,
    required this.summary,
    required this.extras,
    required this.primaryButton,
    required this.secondaryButton,
    required this.releaseNotes,
  });
  final String version;
  final bool enabled;
  final String title;
  final List<String> features;
  final Map<String, OobeFeature> featureOverrides;
  final bool showWelcome;
  final bool showSummary;
  final int maxFeaturePages;
  final OobeFeature? welcome;
  final OobeFeature? summary;
  final List<OobeSummaryItem> extras;
  final OobeButton? primaryButton;
  final OobeButton? secondaryButton;
  final String releaseNotes;
}

@immutable
class OobeOnboardingStep {
  const OobeOnboardingStep({
    required this.id,
    required this.config,
    required this.platforms,
    required this.workModes,
    required this.featureGates,
    required this.enabled,
    required this.allowSkip,
    required this.swipeEnabled,
  });
  final String id;
  final OobeFeature? config;
  final OobePlatformList platforms;
  final List<String> workModes;
  final List<String> featureGates;
  final bool enabled;
  final bool allowSkip;
  final bool swipeEnabled;
}

@immutable
class OobeOnboardingConfig {
  const OobeOnboardingConfig({required this.steps});
  final List<OobeOnboardingStep> steps;
}

@immutable
class OobeConfigBundle {
  const OobeConfigBundle({
    required this.features,
    required this.releases,
    required this.onboarding,
    required this.previews,
    required this.issues,
    this.ui = const {},
  });
  final Map<String, OobeFeature> features;
  final List<OobeRelease> releases;
  final OobeOnboardingConfig onboarding;
  final Map<String, OobePreviewSpec> previews;
  final List<String> issues;

  /// 仅用于测试选择器与预览外壳的文案，不定义任何业务配置或动作。
  final Map<String, String> ui;
}

/// 正式 OOBE 的持久化状态，与测试状态严格分离。
@immutable
class OobeFormalState {
  const OobeFormalState({
    this.onboardingCompleted = false,
    this.lastSeenVersion,
    this.seenFeatures = const {},
    this.seenFeatureRevisions = const {},
    this.dismissedReleases = const {},
  });
  final bool onboardingCompleted;
  final String? lastSeenVersion;
  final Set<String> seenFeatures;
  final Map<String, int> seenFeatureRevisions;
  final Set<String> dismissedReleases;
}

/// 测试会话内全部状态，仅在内存中存活。
class OobeTestSessionState extends ChangeNotifier {
  bool _disposed = false;
  bool enabled = false;
  bool previewRunning = false;
  OobeMode? lastMode;
  Map<String, Object?> values = {};
  String? mockAccount;
  bool mockLoggedIn = false;
  bool mockPrivacyAccepted = false;
  bool themeOverrideActive = false;
  OobeMode? activeMode;
  int generation = 0;

  void clear() {
    enabled = false;
    previewRunning = false;
    values = {};
    mockAccount = null;
    mockLoggedIn = false;
    mockPrivacyAccepted = false;
    themeOverrideActive = false;
    activeMode = null;
    generation++;
    _safeNotify();
  }

  void beginPreview(OobeMode mode) {
    previewRunning = true;
    activeMode = mode;
    lastMode = mode;
    values = {};
    mockAccount = '林知夏';
    mockLoggedIn = false;
    mockPrivacyAccepted = false;
    themeOverrideActive = false;
    generation++;
    _safeNotify();
  }

  void finishPreview() {
    previewRunning = false;
    activeMode = null;
    values = {};
    mockAccount = null;
    mockLoggedIn = false;
    mockPrivacyAccepted = false;
    themeOverrideActive = false;
    _safeNotify();
  }

  void setValue(String key, Object? value) {
    values[key] = value;
    _safeNotify();
  }

  /// 供模拟业务适配器在内存状态变化后通知界面刷新。
  void notify() {
    if (!_disposed) notifyListeners();
  }

  void _safeNotify() => notify();

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
