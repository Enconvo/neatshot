#!/bin/zsh
# Builds a signed (not notarized) universal Release app, DMG and zip on this Mac, e.g. for CI.
# Official releases are also notarized, on the maintainer's Mac.
set -e

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
VERSION="${ENSHOT_VERSION:-1.0.0}"
APP_NAME="NeatShot"
APP_BUNDLE="$PROJECT_DIR/build/Release/$APP_NAME.app"
DIST_DIR="$PROJECT_DIR/dist"

echo "⚡ [1/4] 正在编译 Universal Binary (arm64 + x86_64, 支持 macOS 14.0+)..."
zsh "$PROJECT_DIR/scripts/build-release.sh" "$VERSION"

echo "🔏 [2/4] 正在嵌入 Sparkle 并为 $APP_NAME.app 签名..."
zsh "$PROJECT_DIR/scripts/sign-release.sh" "$APP_BUNDLE"

echo "📦 [3/4] 正在打包发布文件 (.zip 与 .dmg) 至 dist/ 目录..."
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"
ZIP_PATH="$DIST_DIR/${APP_NAME}-v${VERSION}-macOS-universal.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

DMG_STAGING="$DIST_DIR/dmg_staging"
DMG_PATH="$DIST_DIR/${APP_NAME}-v${VERSION}-macOS-universal.dmg"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$DMG_STAGING"

echo "✅ [4/4] 构建完成！"
echo "   • 通用二进制验证: $(lipo -info "$APP_BUNDLE/Contents/MacOS/$APP_NAME")"
echo "   • DMG 安装镜像 : $DMG_PATH"
echo "   • ZIP 压缩包   : $ZIP_PATH"
