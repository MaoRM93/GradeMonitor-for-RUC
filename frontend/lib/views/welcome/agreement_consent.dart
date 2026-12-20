import '../../backend/storage/app_prefs_storage.dart';

/// 固定为本协议首次发布的构建号。后续发布沿用，直到协议再次变更。
abstract final class AgreementConsent {
  static const revision = 147;
  static const _key = 'accepted_agreement_revision';

  static bool get accepted => AppPrefsStorage.readInt(_key) >= revision;

  static bool accept() {
    if (accepted || AppPrefsStorage.write(_key, revision)) return true;
    AppPrefsStorage.reload();
    return false;
  }

  static String phase({required bool completed, bool always = false}) {
    if (!completed) return 'welcome';
    if (!accepted) return 'agreement';
    return always ? 'welcome' : 'main';
  }
}
