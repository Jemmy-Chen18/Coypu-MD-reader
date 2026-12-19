#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/CoypuMD.app"
SRC_DIR="$SCRIPT_DIR/Sources/CoypuMD"
RES_DIR="$SCRIPT_DIR/Resources"

echo "==> Preparing CoypuMD.app bundle at $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p /tmp/swift-cache26

SDK_PATH="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
if [ ! -d "$SDK_PATH" ]; then
  SDK_PATH="$(xcrun --show-sdk-path)"
fi

SWIFT_FILES=(
  "$SRC_DIR/Models/DocumentModels.swift"
  "$SRC_DIR/Models/AnnotationModels.swift"
  "$SRC_DIR/Services/ImagePathResolver.swift"
  "$SRC_DIR/Services/LocalAssetSchemeHandler.swift"
  "$SRC_DIR/Services/WorkspaceManager.swift"
  "$SRC_DIR/Views/SidebarView.swift"
  "$SRC_DIR/Views/InspectorView.swift"
  "$SRC_DIR/Views/SettingsPopoverView.swift"
  "$SRC_DIR/Views/MarkdownEditorView.swift"
  "$SRC_DIR/Views/InlineBlockEditorSheet.swift"
  "$SRC_DIR/Views/MarkdownWebView.swift"
  "$SRC_DIR/Views/ContentView.swift"
  "$SRC_DIR/CoypuMDApp.swift"
)

echo "==> Compiling Swift sources (Release, arm64) with SDK: $SDK_PATH"
swiftc \
  -O \
  -parse-as-library \
  -sdk "$SDK_PATH" \
  -module-cache-path /tmp/swift-cache26 \
  -target arm64-apple-macosx14.0 \
  -framework SwiftUI \
  -framework AppKit \
  -framework WebKit \
  -framework Combine \
  -framework UniformTypeIdentifiers \
  "${SWIFT_FILES[@]}" \
  -o "$APP_BUNDLE/Contents/MacOS/CoypuMD"

echo "==> Copying Info.plist, AppIcon.icns, and offline WebAssets..."
cp "$RES_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$RES_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -R "$RES_DIR/WebAssets" "$APP_BUNDLE/Contents/Resources/WebAssets"

if [ -d "$ROOT_DIR/SampleOCR" ]; then
  cp -R "$ROOT_DIR/SampleOCR" "$APP_BUNDLE/Contents/Resources/SampleOCR"
fi

echo "==> Ad-hoc code signing CoypuMD.app..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Build succeeded: $APP_BUNDLE"
