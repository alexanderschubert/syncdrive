#!/bin/bash
# Erzeugt ios/SyncDrive.xcodeproj aus ios/project.yml (xcodegen: brew install xcodegen).
# Danach: open ios/SyncDrive.xcodeproj, Signing-Team wählen, auf iPhone oder Simulator starten.
set -euo pipefail
cd "$(dirname "$0")/../ios"
xcodegen generate --spec project.yml
