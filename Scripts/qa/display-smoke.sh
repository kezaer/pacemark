#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode=${1:-}
[[ $# -le 1 && (-z "$mode" || "$mode" == "--display-only" || "$mode" == "--probe") ]] || exit 64
qa="$PWD/Scripts/qa/pacemark-qa"

if [[ "$mode" == --probe ]]; then
    first=$("$qa" display probe)
    second=$("$qa" display probe)
    [[ -n "$first" && "$first" == "$second" ]]
    echo "QA display $first reused"
    exit
fi
if [[ "$mode" != --display-only ]]; then
    # Ledger provides the placed display and reuses it for all of its poses.
    exec Scripts/check-test-preferences.sh --allow-qa-profile Scripts/qa/ledger-rhythm.sh
fi

status=0
Scripts/check-test-preferences.sh --allow-qa-profile "$qa" run -- "$PWD/Scripts/qa/display-smoke.sh" --probe || status=$?
if [[ "$status" == 77 ]]; then
    echo 'SKIP: This macOS session cannot create a Pacemark virtual display.'
fi
exit "$status"
