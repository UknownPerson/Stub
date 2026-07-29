#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT_DIR/Stub.xcodeproj"
SCHEME="${SCHEME:-StubMac}"
CONFIGURATION="${CONFIGURATION:-Release}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/dist}"
DERIVED_DATA="${DERIVED_DATA:-$ROOT_DIR/build/${SCHEME}-dmg-derived}"
DMG_PATH="${DMG_PATH:-$OUTPUT_DIR/Stub-macOS.dmg}"
DESTINATION="${DESTINATION:-platform=macOS,arch=$(uname -m)}"

if [[ ! -d "$PROJECT" ]]; then
    echo "找不到工程：$PROJECT" >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

echo "==> 构建已签名的 macOS Release App"
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED_DATA" \
    ONLY_ACTIVE_ARCH=YES \
    build

APP_PATH="$DERIVED_DATA/Build/Products/$CONFIGURATION/Stub.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "构建完成，但没有找到：$APP_PATH" >&2
    exit 1
fi

echo "==> 验证 App 签名"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stub-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
ditto "$APP_PATH" "$STAGE_DIR/Stub.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "==> 生成 DMG"
hdiutil create \
    -volname "Stub" \
    -srcfolder "$STAGE_DIR" \
    -format UDZO \
    -ov \
    "$DMG_PATH"

echo "==> 验证 DMG"
hdiutil verify "$DMG_PATH"

echo ""
echo "DMG 已生成：$DMG_PATH"
echo "安装方式：打开 DMG，将 Stub 拖入‘应用程序’。"
