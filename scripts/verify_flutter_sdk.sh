#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-standard}"
PKG_CFG="${2:-frontend/.dart_tool/package_config.json}"

if [[ ! -f "$PKG_CFG" ]]; then
  echo "ERROR: $PKG_CFG not found" >&2
  exit 1
fi

if [[ "$MODE" == "standard" ]]; then
  if grep -q "flutter_ohos" "$PKG_CFG"; then
    echo "ERROR: standard build/test detected flutter_ohos in $PKG_CFG" >&2
    exit 2
  fi
elif [[ "$MODE" == "ohos" ]]; then
  if ! grep -q "flutter_ohos" "$PKG_CFG"; then
    echo "ERROR: ohos build expected flutter_ohos in $PKG_CFG" >&2
    exit 2
  fi
else
  echo "Usage: $0 <standard|ohos> [package_config.json]" >&2
  exit 1
fi

echo "OK: $PKG_CFG verified for $MODE SDK"
