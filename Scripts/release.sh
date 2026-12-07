#!/bin/bash
# 用 Developer ID 打一版可发给别人的安装盘。
# 不改 Xcode 工程里的 Apple Development 签名，这台电脑上的辅助功能授权保持不变。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REL="$HOME/Library/Developer/AwakeKeeperLite-release"
DEVELOPER_DIR="/Users/xuandou/Downloads/安装包/Xcode.app/Contents/Developer"
export DEVELOPER_DIR

IDENTITY="Developer ID Application: Wuhan Xuanjing Technology Co., Ltd. (C56DCKRJ72)"
KEY="$REL/AuthKey_6CJ5ZJ7NJ9.p8"
KEY_ID="6CJ5ZJ7NJ9"
ISSUER="6850c36c-e0b9-4255-930b-dd25e157f708"
APP="$REL/build/AwakeKeeper Lite.app"
DMG="$REL/AwakeKeeper Lite.dmg"
STAGE="$REL/dmg-src"

if [[ ! -x "$DEVELOPER_DIR/usr/bin/xcodebuild" ]]; then
  echo "找不到 Xcode：$DEVELOPER_DIR" >&2
  exit 1
fi
if [[ ! -f "$KEY" ]]; then
  echo "找不到公证密钥：$KEY" >&2
  exit 1
fi

"$DEVELOPER_DIR/usr/bin/xcodebuild" \
  -project "$ROOT/AwakeKeeperLite.xcodeproj" \
  -target AwakeKeeperLite \
  -configuration Release \
  CONFIGURATION_BUILD_DIR="$REL/build" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  DEVELOPMENT_TEAM=C56DCKRJ72 \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  "OTHER_CODE_SIGN_FLAGS=--timestamp --options runtime" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  build

rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/AwakeKeeper Lite.app"
hdiutil create -volname "AwakeKeeper Lite" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

"$DEVELOPER_DIR/usr/bin/notarytool" submit "$DMG" \
  --key "$KEY" \
  --key-id "$KEY_ID" \
  --issuer "$ISSUER" \
  --wait

xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
cp "$DMG" "$HOME/Desktop/AwakeKeeper Lite.dmg"

echo "安装盘已放到桌面：~/Desktop/AwakeKeeper Lite.dmg"
