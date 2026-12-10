#!/bin/bash
# The display checks formerly run for every UI change. Keep artifacts with the Xiabo receipt.
set -euo pipefail
cd "$(dirname "$0")/../.."
export CI=true PACEMARK_SHARED_TEST_MACHINE=1
output=${STUDIO_RECEIPTS:-$PWD/.build/qa}
mkdir -p "$output"
live=Scripts/qa/require-live.sh
guard=Scripts/check-test-preferences.sh
"$guard" swift test --package-path Tools/PacemarkQA
python3 -B Scripts/qa/test-rendered-layout.py
"$live" "QA display connection and teardown" -- Scripts/qa/display-smoke.sh --display-only
"$live" "Ledger rhythm geometry" -- "$guard" --allow-qa-profile Scripts/qa/ledger-rhythm.sh
Scripts/check-product-rules.sh --packaged-defaults "Pacemark Demo.app"
export PACEMARK_QA_SOURCE_APP="$PWD/Pacemark Demo.app"
"$live" "Ledger hover tips" -- "$guard" --allow-qa-profile Scripts/qa/pacemark-qa run -- \
    python3 -B Scripts/qa/ledger-hover-tips.py "$output/ledger-hover-tips"
swift build
PACEMARK_QA_RASTER_BINARY="$PWD/.build/debug/Pacemark" \
    Scripts/qa/rendered-matrix.sh "$output/rendered-raster" --raster-only
for scale in 1 2; do
    "$live" "live ${scale}x rendered matrix" -- Scripts/qa/rendered-matrix.sh "$output/rendered-${scale}x" \
        --profile smoke --live-only --live-budget 720 --scale "$scale"
done
Scripts/build-app.sh --deps-only
Scripts/qa/test-app-layout-1x.sh
