#!/usr/bin/env bash
set -euo pipefail

# GradeMonitor Android 签名 APK 构建脚本
# - 版本号默认直接同步自 frontend/pubspec.yaml（与桌面端同版同发，如 110.1.0+201 -> 110.1.0.201）
# - 自动将同步后的版本号写入 frontend/android/android_version.properties
# - 使用 frontend/android/key.properties 指向的发布证书签名，并用 apksigner 验签

NO_BUMP=false
for arg in "$@"; do
  case "$arg" in
    --no-bump) NO_BUMP=true ;;
    *)
      echo "未知参数: $arg" >&2
      exit 1
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FRONTEND_DIR="$ROOT_DIR/frontend"
PUBSPEC_FILE="$FRONTEND_DIR/pubspec.yaml"
VERSION_FILE="$FRONTEND_DIR/android/android_version.properties"
KEY_PROPS="$FRONTEND_DIR/android/key.properties"
DIST_DIR="$ROOT_DIR/dist"

if [ ! -f "$PUBSPEC_FILE" ]; then
  echo "缺少 pubspec.yaml: $PUBSPEC_FILE" >&2
  exit 1
fi

if [ ! -f "$KEY_PROPS" ]; then
  echo "缺少签名配置文件: $KEY_PROPS（请先生成发布 keystore）" >&2
  exit 1
fi

PUBSPEC_VER="$(grep -E '^version:[[:space:]]*' "$PUBSPEC_FILE" | head -n 1 | sed -E 's/^version:[[:space:]]*//' | tr -d '[:space:]')"
if [[ ! "$PUBSPEC_VER" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)\+([0-9]+)$ ]]; then
  echo "pubspec.yaml 版本号格式异常（应为 X.Y.Z+B）: $PUBSPEC_VER" >&2
  exit 1
fi

MAJOR="${BASH_REMATCH[1]}"
MINOR="${BASH_REMATCH[2]}"
PATCH="${BASH_REMATCH[3]}"
BUILD="${BASH_REMATCH[4]}"

cat > "$VERSION_FILE" <<EOF
versionMajor=${MAJOR}
versionMinor=${MINOR}
versionPatch=${PATCH}
versionBuild=${BUILD}
EOF

VERSION_NAME="${MAJOR}.${MINOR}.${PATCH}.${BUILD}"
VERSION_CODE=$((10#$MAJOR * 1000000 + 10#$MINOR * 10000 + 10#$PATCH * 100 + 10#$BUILD))
echo "==> 开始构建 GradeMonitor Android Release APK: v${VERSION_NAME} (versionCode=${VERSION_CODE})"

DART_DEFINE_ARGS=()
CHANNEL_FILE="$ROOT_DIR/.local/channel.json"
if [ -x "$ROOT_DIR/.local/publish.sh" ]; then
  "$ROOT_DIR/.local/publish.sh" gen-bundle --out "$CHANNEL_FILE" >/dev/null 2>&1 || true
fi
if [ -f "$CHANNEL_FILE" ]; then
  echo "==> 已检测到国内主源配置 (.local/channel.json)，注入国内外双源（国内源优先）"
  DART_DEFINE_ARGS+=(--dart-define-from-file="$CHANNEL_FILE")
fi

cd "$FRONTEND_DIR"
flutter build apk --release --build-name="${VERSION_NAME}" --build-number="${BUILD}" "${DART_DEFINE_ARGS[@]}"

SRC_APK="$FRONTEND_DIR/build/app/outputs/flutter-apk/app-release.apk"
if [ ! -f "$SRC_APK" ]; then
  echo "未找到构建产物: $SRC_APK" >&2
  exit 1
fi

# 全平台统一命名规范：
#   GradeMonitor_xxx.x.x.xxx_<OS>_<Platform>.dmg/exe/apk
#   默认按 APK 内 ABI 自动判定（多架构为 Universal，单 arm64-v8a 为 arm64），可通过 GM_ARCH 覆盖。
DETECTED_ARCH="Universal"
ABI_COUNT="$(unzip -Z1 "$SRC_APK" 'lib/*/libflutter.so' 2>/dev/null | wc -l | tr -d '[:space:]')"
if [ "$ABI_COUNT" = "1" ]; then
  ONLY_ABI="$(unzip -Z1 "$SRC_APK" 'lib/*/libflutter.so' 2>/dev/null | head -n 1)"
  case "$ONLY_ABI" in
    lib/arm64-v8a/*) DETECTED_ARCH="arm64" ;;
    lib/x86_64/*) DETECTED_ARCH="x64" ;;
    lib/armeabi-v7a/*) DETECTED_ARCH="arm32" ;;
  esac
fi
ARCH="${GM_ARCH:-$DETECTED_ARCH}"

mkdir -p "$DIST_DIR"
OUT_APK="$DIST_DIR/GradeMonitor_${VERSION_NAME}_Android_${ARCH}.apk"
if [ -d "$HOME/Desktop" ]; then
  DESKTOP_DIR="$HOME/Desktop"
elif [ -d "/Users/${USER:-admin}/Desktop" ]; then
  DESKTOP_DIR="/Users/${USER:-admin}/Desktop"
else
  DESKTOP_DIR="/Users/admin/Desktop"
fi
DESKTOP_APK="$DESKTOP_DIR/GradeMonitor_${VERSION_NAME}_Android_${ARCH}.apk"
cp -f "$SRC_APK" "$OUT_APK"
if [ -d "$DESKTOP_DIR" ]; then
  cp -f "$SRC_APK" "$DESKTOP_APK"
fi

# 校验 APK 签名
APKSIGNER=""
if [ -n "${ANDROID_HOME:-}" ] && [ -d "$ANDROID_HOME/build-tools" ]; then
  LATEST_BT="$(ls -1 "$ANDROID_HOME/build-tools" | sort -V | tail -n 1)"
  if [ -x "$ANDROID_HOME/build-tools/$LATEST_BT/apksigner" ]; then
    APKSIGNER="$ANDROID_HOME/build-tools/$LATEST_BT/apksigner"
  fi
fi

if [ -n "$APKSIGNER" ]; then
  echo "==> 使用 apksigner 校验 APK 签名..."
  "$APKSIGNER" verify --print-certs "$OUT_APK"
else
  echo "⚠️ 未找到 apksigner，跳过命令行验签（APK 已由 Gradle release signingConfig 签名）"
fi

SHA256="$(shasum -a 256 "$OUT_APK" | awk '{print $1}')"
SIZE="$(ls -lh "$OUT_APK" | awk '{print $5}')"
echo "==> 构建完成:"
echo "    桌面产物: $DESKTOP_APK"
echo "    归档产物: $OUT_APK"
echo "    版本: ${VERSION_NAME} (code ${BUILD})"
echo "    大小: ${SIZE}"
echo "    SHA-256: ${SHA256}"

echo "==> 版本已与桌面端 pubspec.yaml 对齐: ${VERSION_NAME} (versionCode=${VERSION_CODE})"
