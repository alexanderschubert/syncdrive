#!/bin/bash
# Baut SyncDrive.app (unsigniert, ad-hoc) nach build/SyncDrive.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product SyncDriveApp
APP=build/SyncDrive.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/SyncDriveApp" "$APP/Contents/MacOS/SyncDrive"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SyncDrive</string>
<key>CFBundleDisplayName</key><string>SyncDrive</string>
<key>CFBundleIdentifier</key><string>de.alexanderschubert.syncdrive</string>
<key>CFBundleExecutable</key><string>SyncDrive</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>SyncDrive verbindet sich mit deinem Unraid-Server im lokalen Netz.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
# Symbol aus docs/logo.svg (best effort)
if qlmanage -t -s 1024 -o build docs/logo.svg >/dev/null 2>&1 && [ -f build/logo.svg.png ]; then
  I=build/AppIcon.iconset; rm -rf $I; mkdir -p $I
  for s in 16 32 128 256 512; do
    sips -z $s $s build/logo.svg.png --out $I/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) build/logo.svg.png --out $I/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns $I -o "$APP/Contents/Resources/AppIcon.icns" && \
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi
codesign --force --sign - "$APP" >/dev/null
echo "Fertig: $APP"
