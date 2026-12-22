#!/bin/sh
# Builds "Worktree Widget.app" with its WidgetKit extension. Needs only the Command Line Tools, not Xcode.
# ./build.sh            build into build/
# ./build.sh --install  also copy it to ~/Applications and start it
set -e
cd "$(dirname "$0")"
APP="build/Worktree Widget.app"
EXT="$APP/Contents/PlugIns/WorktreeStatus.appex"
ID=de.denis98.worktreewidget
TARGET="$(uname -m)-apple-macos14"
VERSION=1.0
BUILD=$(date +%Y%m%d%H%M%S)  # a new number for every build, or macOS keeps showing the old extension
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$EXT/Contents/MacOS" "$EXT/Contents/Resources"

SHARED="Sources/Agent.swift Sources/Core.swift Sources/Status.swift"
swiftc -O -target "$TARGET" $SHARED Sources/Model.swift Sources/HelpView.swift Sources/MainView.swift Sources/Snapshot.swift Sources/SelfTest.swift \
    Sources/main.swift -o "$APP/Contents/MacOS/WorktreeWidget" &
APP_BUILD=$!
swiftc -O -target "$TARGET" -parse-as-library -application-extension $SHARED Sources/Widget.swift \
    -o "$EXT/Contents/MacOS/WorktreeStatus" -Xlinker -e -Xlinker _NSExtensionMain
wait $APP_BUILD
cp -R Resources/*.lproj Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/*.lproj Resources/AppIcon.icns "$EXT/Contents/Resources/"

# plist <file> <bundle id> <executable> <type> <more keys>
plist() {
    cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>Worktree Widget</string>
<key>CFBundleDisplayName</key><string>Worktree Widget</string>
<key>CFBundleExecutable</key><string>$3</string>
<key>CFBundlePackageType</key><string>$4</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
$5
</dict></plist>
PLIST
}
plist "$APP/Contents/Info.plist" $ID WorktreeWidget APPL "<key>LSUIElement</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>$ID</string><key>CFBundleURLSchemes</key><array><string>worktreewidget</string></array></dict></array>"
plist "$EXT/Contents/Info.plist" $ID.status WorktreeStatus 'XPC!' '<key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>'

# WidgetKit requires the sandbox. Inside it, the widget may only read what the app wrote for it.
ENTITLEMENTS=$(mktemp)
trap 'rm -f "$ENTITLEMENTS"' EXIT
cat > "$ENTITLEMENTS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
<array><string>/Library/Application Support/Worktree Widget/</string></array>
</dict></plist>
PLIST
codesign --force --sign - --entitlements "$ENTITLEMENTS" "$EXT"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "$1" = --install ]; then
    DEST="$HOME/Applications/Worktree Widget.app"
    pkill -f "$DEST/Contents/MacOS/WorktreeWidget" && sleep 1
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    open "$DEST"
    echo "Installed $DEST"
fi
