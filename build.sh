#!/usr/bin/env bash
# Build the menu-bar-only .app bundle from main.swift (macOS 14+).
set -euo pipefail

APP_NAME="OpenRouter Menubar Widget"
EXECUTABLE="OpenRouterMenubarWidget"
BUNDLE_ID="com.zerrtika.openrouter-credits"
VERSION="0.0.1"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
CONTENTS="$APP/Contents"
MACOS_DIR="$CONTENTS/MacOS"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Xcode command line tools first:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

echo "Building $APP_NAME.app ..."
rm -rf "$APP"
mkdir -p "$MACOS_DIR"

# -parse-as-library is required because @main lives in a file named main.swift.
swiftc -O -swift-version 5 -parse-as-library \
  -framework SwiftUI -framework AppKit -framework Security -framework LocalAuthentication \
  "$ROOT/main.swift" -o "$MACOS_DIR/$EXECUTABLE"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$EXECUTABLE</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleGetInfoString</key>
    <string>$APP_NAME $VERSION by Zerrtika</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Zerrtika</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST

mkdir -p "$CONTENTS/Resources"
cp "$ROOT/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

# Ad-hoc signing gives the Keychain a stable identity for this build, so saved keys keep
# working across launches without a password prompt.
xattr -cr "$APP" 2>/dev/null || true
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "warning: ad-hoc signing failed; Keychain access may ask again."

echo "Built: $APP"
echo "Open it with: open \"$APP\""
echo "If macOS blocks the app, right-click it and choose Open."
