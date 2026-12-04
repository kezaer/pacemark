#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode=${1:-}
[[ $# -le 1 && (-z "$mode" || "$mode" == "--record") ]] || exit 64

qa="$PWD/Scripts/qa/pacemark-qa"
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
Tools/PacemarkQA/.build/debug/PacemarkQA preflight --accessibility-only
status=0
fixtures=(ledger-solo ledger-rhythm ledger-groups ledger-single-detail banked-connected capability-failure sign-in spend-states reset-feedback)
geometry=(python3 -B Scripts/qa/ledger-geometry.py)
for fixture in "${fixtures[@]}"; do
    summary=(off off)
    if [[ "$fixture" == ledger-groups ]]; then summary=(tightest nextReset); fi
    scenario=$fixture
    long_lists=scroll
    extra=()
    if [[ "$fixture" == banked-connected ]]; then long_lists=columns; fi
    if [[ "$fixture" == reset-feedback ]]; then
        scenario=banked-resets
        extra=(--use-reset)
    fi
    for appearance in light dark; do
        name="$fixture-$appearance"
        "$qa" launch --scenario "$scenario" --appearance "$appearance" --account-layout ledger \
            --popover --long-lists "$long_lists" --summary-slots "${summary[@]}" ${extra[@]+"${extra[@]}"}
        if [[ "$fixture" == reset-feedback ]]; then
            "$qa" ax press ledger.bankedResets --window popover
            sleep 0.5
            "$qa" ax press ledger.resetConfirm --window popover
            for _ in {1..20}; do
                "$qa" ax tree --window popover > "$out/$name.ax.txt"
                if grep -Fq 'ledger.resetError' "$out/$name.ax.txt"; then break; fi
                sleep 0.25
            done
        fi
        if ! "$qa" check --window popover > "$out/$name.ax.json"; then
            echo "Ledger QA checks failed for $name. See $out/$name.ax.json" >&2
            exit 1
        fi
        "${geometry[@]}" "$out/$name.ax.json" --fixture "$fixture" > "$out/$name.geometry.json"
        if [[ "$mode" != --record ]]; then
            "${geometry[@]}" "$out/$name.geometry.json" --compare "$reference/$fixture.geometry.json" || status=1
        fi
    done
    if [[ "$mode" == --record ]]; then
        "${geometry[@]}" "$out/$fixture-dark.geometry.json" --compare "$out/$fixture-light.geometry.json" || status=1
    fi
done
if [[ "$mode" == --record && "$status" == 0 ]]; then
    mkdir -p "$reference"
    for fixture in "${fixtures[@]}"; do
        cp "$out/$fixture-light.geometry.json" "$reference/$fixture.geometry.json"
    done
fi
exit "$status"
