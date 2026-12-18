import 'dart:convert';
import 'dart:io';

import '../../../../backend/storage/cache_storage.dart';
import '../models/oobe_models.dart';

/// 未来正式 OOBE 的持久化接口（onboardingCompleted / lastSeenVersion /
/// seenFeatures / seenFeatureRevisions / dismissedReleases）。
///
/// 当前正式自动入口未接入，测试预览不得调用本类写入方法。
class OobeStateStorage {
  OobeStateStorage._();

  static const String fileName = 'oobe_state.json';
  static String? debugFilePath;
  static String get _path =>
      debugFilePath ?? CacheStorage.getDataFilePath(fileName);

  static OobeFormalState loadFormal() {
    try {
      final file = File(_path);
      if (!file.existsSync()) return const OobeFormalState();
      final raw = jsonDecode(file.readAsStringSync());
      if (raw is! Map) return const OobeFormalState();
      final features = <String>{};
      final seenRaw = raw['seenFeatures'];
      if (seenRaw is List) {
        features.addAll(seenRaw.whereType<String>());
      }
      final revisions = <String, int>{};
      final revRaw = raw['seenFeatureRevisions'];
      if (revRaw is Map) {
        revRaw.forEach((k, v) {
          if (v is int) revisions[k.toString()] = v;
        });
      }
      final dismissed = <String>{};
      final dismissedRaw = raw['dismissedReleases'];
      if (dismissedRaw is List)
        dismissed.addAll(dismissedRaw.whereType<String>());
      final last = raw['lastSeenVersion'];
      return OobeFormalState(
        onboardingCompleted: raw['onboardingCompleted'] == true,
        lastSeenVersion: last is String && last.isNotEmpty ? last : null,
        seenFeatures: features,
        seenFeatureRevisions: revisions,
        dismissedReleases: dismissed,
      );
    } catch (_) {
      return const OobeFormalState();
    }
  }

  static bool saveFormal(OobeFormalState state) {
    try {
      CacheStorage.atomicWriteJson(_path, {
        'schemaVersion': 1,
        'onboardingCompleted': state.onboardingCompleted,
        'lastSeenVersion': state.lastSeenVersion,
        'seenFeatures': state.seenFeatures.toList(),
        'seenFeatureRevisions': state.seenFeatureRevisions,
        'dismissedReleases': state.dismissedReleases.toList(),
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  static OobeFormalState markOnboardingCompleted(
    OobeFormalState state, {
    String? version,
  }) {
    final next = OobeFormalState(
      onboardingCompleted: true,
      lastSeenVersion: version ?? state.lastSeenVersion,
      seenFeatures: state.seenFeatures,
      seenFeatureRevisions: state.seenFeatureRevisions,
      dismissedReleases: state.dismissedReleases,
    );
    saveFormal(next);
    return next;
  }

  static OobeFormalState markReleaseSeen(
    OobeFormalState state, {
    required String version,
    required List<String> featureIds,
    required Map<String, int> revisions,
    required bool introShown,
  }) {
    final next = OobeFormalState(
      onboardingCompleted: state.onboardingCompleted,
      lastSeenVersion: version,
      seenFeatures: {...state.seenFeatures, ...featureIds},
      seenFeatureRevisions: {...state.seenFeatureRevisions, ...revisions},
      dismissedReleases: introShown
          ? {...state.dismissedReleases, version}
          : state.dismissedReleases,
    );
    saveFormal(next);
    return next;
  }

  static void resetForTest() {
    debugFilePath = null;
  }
}
