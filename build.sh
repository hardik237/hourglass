#!/bin/bash
# Build Hourglass.app.   ./build.sh          -> build/Hourglass.app
#                        ./build.sh install  -> also copy to ~/Applications and launch
#                        ./build.sh demo     -> run a 2-minute "10-hour day" to preview the alerts
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=build/Hourglass.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Hourglass "$APP/Contents/MacOS/Hourglass"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

case "${1:-}" in
  install)
    pkill -x Hourglass 2>/dev/null || true
    mkdir -p ~/Applications
    rm -rf ~/Applications/Hourglass.app
    cp -R "$APP" ~/Applications/
    open ~/Applications/Hourglass.app
    echo "Installed and launched ~/Applications/Hourglass.app"
    ;;
  demo)
    exec .build/release/Hourglass --demo
    ;;
esac
