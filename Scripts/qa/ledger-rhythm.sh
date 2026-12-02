#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode=${1:-}
[[ $# -le 1 && (-z "$mode" || "$mode" == "--record") ]] || exit 64

qa="$PWD/Scripts/qa/pacemark-qa"
helper="$PWD/Tools/PacemarkQA/.build/debug/PacemarkQA"
reference="$PWD/Scripts/qa/ledger-reference"
mkdir -p .build/qa
out=$(mktemp -d "$PWD/.build/qa/ledger-rhythm.XXXXXX")
echo "Ledger capture evidence: $out"
export PACEMARK_QA_SESSION="$out"
export PACEMARK_QA_PASS_LOG="$out/session.log"

if [[ -z "${PACEMARK_QA_SOURCE_APP:-}" ]]; then
    export PACEMARK_QA_SOURCE_APP="$PWD/Pacemark Demo.app"
    Scripts/build-app.sh demo > "$out/build.log" 2>&1 || { tail -80 "$out/build.log" >&2; exit 1; }
fi
"$qa" display up
trap '"$qa" display down' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
status=0
fixtures=(ledger-solo ledger-rhythm ledger-groups)
for fixture in "${fixtures[@]}"; do
    summary=(off off)
    if [[ "$fixture" == ledger-groups ]]; then summary=(tightest nextReset); fi
    for appearance in light dark; do
        name="$fixture-$appearance"
        "$qa" launch --scenario "$fixture" --appearance "$appearance" --account-layout ledger \
            --popover --long-lists scroll --summary-slots "${summary[@]}"
        "$qa" shot "$out/$name.png" --window popover
        "$qa" check --window popover > "$out/$name.ax.json"
        python3 -B Scripts/qa/ledger-geometry.py "$out/$name.ax.json" > "$out/$name.geometry.json"
        if [[ "$mode" != --record ]]; then
            diff -u "$reference/$fixture.geometry.json" "$out/$name.geometry.json" || status=1
            "$helper" compare-captures "$reference/$name.png" "$out/$name.png" "$out/$name.diff.png" || status=1
        fi
    done
    if [[ "$mode" == --record ]]; then
        diff -u "$out/$fixture-light.geometry.json" "$out/$fixture-dark.geometry.json" || status=1
    fi
done
if [[ "$mode" == --record && "$status" == 0 ]]; then
    mkdir -p "$reference"
    for fixture in "${fixtures[@]}"; do
        cp "$out/$fixture-light.geometry.json" "$reference/$fixture.geometry.json"
        cp "$out/$fixture-light.png" "$out/$fixture-dark.png" "$reference/"
    done
fi
exit "$status"
