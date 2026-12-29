#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FLUTTER_BIN="${STANDARD_FLUTTER_BIN:-flutter}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cp -R "$ROOT_DIR/frontend/lib" \
      "$ROOT_DIR/frontend/test" \
      "$ROOT_DIR/frontend/assets" \
      "$ROOT_DIR/frontend/pubspec.yaml" \
      "$ROOT_DIR/frontend/pubspec.lock" \
      "$TMP_DIR/"

cd "$TMP_DIR"
"$FLUTTER_BIN" pub get --offline >/dev/null
"$ROOT_DIR/scripts/verify_flutter_sdk.sh" standard "$TMP_DIR/.dart_tool/package_config.json"

if [[ $# -eq 0 ]]; then
  "$FLUTTER_BIN" test --no-pub \
    test/portal_phase1_test.dart \
    test/portal_download_service_test.dart \
    test/ohos_platform_service_test.dart \
    test/timetable_core_test.dart \
    test/exam_schedule_service_test.dart \
    test/activities_provider_test.dart
else
  "$FLUTTER_BIN" test --no-pub "$@"
fi
