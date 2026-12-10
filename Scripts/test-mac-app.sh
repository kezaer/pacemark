#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
action=test
if [[ ${1:-} == --build-for-testing ]]; then
    action=build-for-testing
    shift
fi
exec Scripts/check-test-preferences.sh xcodebuild \
    -project Pacemark.xcodeproj -scheme PacemarkAppTests \
    -destination 'platform=macOS' -derivedDataPath ./.xcode-derived \
    "$@" PACEMARK_HOST_BUNDLE_ID=org.pacemark.tests.host CODE_SIGNING_ALLOWED=NO "$action"
