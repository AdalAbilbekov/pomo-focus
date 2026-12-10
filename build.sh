#!/bin/zsh
# Собирает PomodoroFocus.app в этой папке
set -e
cd "$(dirname "$0")"

APP=PomodoroFocus.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp sound.m4a $APP/Contents/Resources/

swiftc -O -swift-version 5 -target arm64-apple-macos13 main.swift Heatmap.swift Sync.swift -o $APP/Contents/MacOS/PomodoroFocus

cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>PomodoroFocus</string>
    <key>CFBundleIdentifier</key><string>local.pomodorofocus</string>
    <key>CFBundleName</key><string>PomodoroFocus</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>Чтобы во время фокуса оставлять открытой только выбранную вкладку Chrome.</string>
</dict>
</plist>
EOF

echo "Готово: $APP"
