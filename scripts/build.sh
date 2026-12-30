#!/bin/bash
# Builds and tests the app, moves it to ~/Applications, and starts it on first install or if it was running.
# Needs only the Command Line Tools. With --no-install it stays in build/ for a look; delete it afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/installed-app.sh
if [[ "${1:-}" != --no-install ]]; then check_app; fi
APP=build/Moorenest.app
rm -rf "$APP" build/AppIcon.iconset; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -wmo -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$APP/Contents/MacOS/Moorenest"
"$APP/Contents/MacOS/Moorenest" --render-app-icon build/AppIcon.iconset
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" build/AppIcon.iconset
# LSUIElement: no Dock icon when it opens at login. The app asks for one while its window is open.
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.pislop.moorenest</string>
<key>CFBundleName</key><string>Moorenest</string>
<key>CFBundleExecutable</key><string>Moorenest</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/Moorenest" --check > build/check.log || { cat build/check.log >&2; exit 1; }
if [[ "${1:-}" == --no-install ]]; then echo "Built $PWD/$APP"; exit 0; fi

stop_app
mkdir -p "$HOME/Applications"
# Moved, not copied: with a second copy in build/, macOS can open that one at login, next to the installed one.
rm -rf "$DEST"; mv "$APP" "$DEST"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
"$LSREGISTER" -f "$DEST"
case $START in first) open "$DEST" ;; running) open -g "$DEST" --args --background ;; esac
echo "Installed $DEST"
