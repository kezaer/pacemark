#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode=${1:-}
[[ $# -le 1 && (-z "$mode" || "$mode" == "--display-only") ]] || exit 64
package=Tools/PacemarkQA
swift build --package-path "$package"
guard=Scripts/check-test-preferences.sh
cycle=(python3 Scripts/qa/display_session.py "$package/.build/debug/PacemarkQA")

status=0
"$guard" --allow-qa-profile "${cycle[@]}" || status=$?
if [[ "$status" == 77 ]]; then
    echo 'SKIP: This macOS session cannot create a Pacemark virtual display.'
    exit 77
fi
[[ "$status" == 0 ]] || exit "$status"

# The second cycle must reuse the first cycle's profile.
if ! "$guard" "${cycle[@]}"; then
    echo 'The second QA display cycle did not pass the strict inventory.' >&2
    exit 1
fi

if [[ "$mode" != --display-only ]]; then
    "$guard" Scripts/qa/ledger-rhythm.sh
fi
