#!/bin/bash
# Baut die iOS-App für den Simulator nach build/SyncDrive-iOS.app (ohne Xcode-Projekt, ohne Signierung).
# Für ein echtes iPhone (Signierung, später File Provider und Fotosicherung) braucht es ein Xcode-Projekt.
set -euo pipefail
cd "$(dirname "$0")/.."
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
ARCH="$(uname -m)"; [ "$ARCH" = "arm64" ] || ARCH="x86_64"
TRIPLE="$ARCH-apple-ios17.0-simulator"

swift build -c debug --product SyncDriveiOS --triple "$TRIPLE" --sdk "$SDK" --scratch-path .build-ios
BIN="$(swift build -c debug --product SyncDriveiOS --triple "$TRIPLE" --sdk "$SDK" --scratch-path .build-ios --show-bin-path)"

APP=build/SyncDrive-iOS.app
rm -rf "$APP"; mkdir -p "$APP"
cp "$BIN/SyncDriveiOS" "$APP/SyncDrive"
python3 - "$APP/Info.plist" <<'PY'
import plistlib, sys
base = plistlib.load(open("deploy/ios/Info.plist", "rb"))
base.update({
    "CFBundleName": "SyncDrive", "CFBundleExecutable": "SyncDrive",
    "CFBundleIdentifier": "de.alexanderschubert.syncdrive.ios", "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "1",
    "CFBundleSupportedPlatforms": ["iPhoneSimulator"], "MinimumOSVersion": "17.0",
    "UIDeviceFamily": [1, 2], "LSRequiresIPhoneOS": True,
    "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"],
})
plistlib.dump(base, open(sys.argv[1], "wb"))
PY
codesign --force --sign - "$APP" >/dev/null
echo "Fertig: $APP"
