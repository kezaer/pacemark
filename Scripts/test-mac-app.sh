#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec Scripts/check-test-preferences.sh xcodebuild \
    -project Pacemark.xcodeproj -scheme PacemarkAppTests \
    -destination 'platform=macOS' -derivedDataPath ./.xcode-derived \
    "$@" PACEMARK_HOST_BUNDLE_ID=org.pacemark.tests.host CODE_SIGNING_ALLOWED=NO test
