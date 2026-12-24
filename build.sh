#!/bin/zsh
# Builds Mac Tweaks.app into ./build. Signs ad hoc unless SIGN_IDENTITY names a code-signing identity
# (a stable identity keeps the Accessibility permission across rebuilds).
#   ./build.sh              build
#   ./build.sh --install    build, then move it to /Applications and open it
set -euo pipefail
cd "${0:A:h}"
APP="build/Mac Tweaks.app"
EXTRA=(${=MT_EXTRA_SOURCES:-})
FLAGS=(${=MT_SWIFT_FLAGS:-})
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos26.0" $FLAGS Sources/*.swift $EXTRA -o "$APP/Contents/MacOS/Mac Tweaks"
cp Resources/mirror.py Resources/phoneaudio.py Resources/card-page.html Resources/card-wait.html "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp LICENSE Resources/MenuBarHider-LICENSE "$APP/Contents/Resources/"
# hardened runtime: no other program can inject code and borrow the app's permissions
codesign --force --sign "${SIGN_IDENTITY:--}" -i com.uonknomew.mactweaks --options runtime --entitlements Resources/MacTweaks.entitlements "$APP"
echo "built $APP"
if [[ "${1:-}" == "--install" ]]; then
  osascript -e 'quit app id "com.uonknomew.mactweaks"' 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/Mac Tweaks.app"
  mv "$APP" /Applications/
  open "/Applications/Mac Tweaks.app"
fi
