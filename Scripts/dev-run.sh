#!/bin/bash
# Local build, test and QA tasks that Xiabo queues (see docs/ci.md). Run them with
# `Scripts/ci.sh run dev-<task>` or `Scripts/ci.sh run -- Scripts/dev-run.sh <task> [args]`,
# not directly, so agents on one Mac never collide. Output lands in $STUDIO_RECEIPTS under Xiabo.
set -euo pipefail
cd "$(dirname "$0")/.."
usage='Usage: dev-run.sh swift-test|mac-app-tests|ui-pass [--mode]|ledger-rhythm [--record]'
task=${1:?$usage}
shift
out=${STUDIO_RECEIPTS:-$PWD/.build/qa}
mkdir -p "$out"
case "$task" in
    swift-test)
        exec Scripts/check-test-preferences.sh swift test "$@" ;;
    mac-app-tests)
        Scripts/build-app.sh --deps-only
        exec Scripts/test-mac-app.sh "$@" ;;
    ui-pass)
        mode=${1:-}
        [[ $# -le 1 ]] || { echo "$usage" >&2; exit 64; }
        dir="$out/ui-pass${mode}-$(date +%H%M%S)"
        echo "UI pass output: $dir"
        if [[ -n "$mode" ]]; then exec Scripts/qa/ui-pass.sh "$dir" "$mode"; fi
        exec Scripts/qa/ui-pass.sh "$dir" ;;
    ledger-rhythm)
        status=0
        Scripts/qa/ledger-rhythm.sh "$@" || status=$?
        # The script writes its evidence under .build/qa; keep a copy with the receipt.
        latest=$(ls -td .build/qa/ledger-rhythm.* 2>/dev/null | head -1 || true)
        if [[ -n "$latest" && "$out" != "$PWD/.build/qa" ]]; then cp -R "$latest" "$out/"; fi
        exit "$status" ;;
    *)
        echo "$usage" >&2; exit 64 ;;
esac
