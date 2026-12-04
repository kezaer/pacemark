#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
log=$(mktemp)
trap 'rm -f "$log"' EXIT
TEST_RUNNER_PACEMARK_TEST_BACKING_SCALE=1 Scripts/test-mac-app.sh \
    -only-testing:PacemarkAppTests/PopoverColumnsSizingTests \
    -only-testing:PacemarkAppTests/PopoverWindowHeightFitTests \
    -only-testing:PacemarkAppTests/LedgerHostedGeometryTests | tee "$log"
if ! grep -Fq 'Pacemark layout host backing scale: 1x' "$log"; then
    echo 'XCTest did not verify the requested 1x AppKit and SwiftUI layout scale.' >&2
    exit 1
fi
