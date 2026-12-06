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
if [[ -z "${PACEMARK_QA_SOURCE_APP:-}" ]]; then
    export PACEMARK_QA_SOURCE_APP="$PWD/Pacemark Demo.app"
    Scripts/build-app.sh demo > "$out/build.log" 2>&1 || { tail -80 "$out/build.log" >&2; exit 1; }
fi
display_up=0
start_display() {
    export PACEMARK_QA_DISPLAY_SCALE="$1"
    export PACEMARK_QA_SESSION="$out-$1"
    export PACEMARK_QA_PASS_LOG="$out/session-$1x.log"
    "$qa" display up
    display_up=1
}
stop_display() {
    if [[ "$display_up" == 1 ]]; then
        "$qa" display down
        display_up=0
    fi
}
check_footer() {
    local scale=$1 appearance surface name
    for appearance in light dark; do
        for surface in standard solid; do
            local extra=()
            if [[ "$surface" == solid ]]; then extra=(--increase-contrast); fi
            name="$out/footer-${scale}x-$appearance-$surface"
            "$qa" launch --scenario ledger-solo --appearance "$appearance" --account-layout ledger \
                --popover --ledger-geometry --summary-slots off off ${extra[@]+"${extra[@]}"}
            "$qa" placement
            "$qa" check --window popover > "$name.ax.json"
            "$qa" shot "$name.png" --window popover-edge
            "$helper" ledger-footer "$name.png" "$name.ax.json" "$scale" | tee "$name.txt"
        done
    done
}
trap stop_display EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
start_display 2
"$helper" preflight
status=0
fixtures=(ledger-solo ledger-rhythm ledger-groups ledger-single-detail ledger-chip-centering banked-connected capability-failure sign-in spend-states reset-feedback)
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
        extra=(--use-reset --reset-feedback)
    fi
    for appearance in light dark; do
        name="$fixture-$appearance"
        "$qa" launch --scenario "$scenario" --appearance "$appearance" --account-layout ledger \
            --popover --ledger-geometry --long-lists "$long_lists" --summary-slots "${summary[@]}" ${extra[@]+"${extra[@]}"}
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
check_card_rhythm() {
    local scale=$1 appearance name
    for appearance in light dark; do
        name="$out/ledger-card-insets-${scale}x-$appearance"
        "$qa" launch --scenario ledger-card-insets --appearance "$appearance" --account-layout ledger \
            --popover --ledger-geometry --summary-slots off off
        "$qa" geometry --window popover > "$name.ax.json"
        "${geometry[@]}" "$name.ax.json" --fixture ledger-card-insets --scale "$scale" > "$name.geometry.json"
    done
}
check_card_rhythm 2
check_footer 2
stop_display
start_display 1
check_card_rhythm 1
check_footer 1
stop_display
if [[ "$mode" == --record && "$status" == 0 ]]; then
    mkdir -p "$reference"
    for fixture in "${fixtures[@]}"; do
        cp "$out/$fixture-light.geometry.json" "$reference/$fixture.geometry.json"
    done
fi
exit "$status"
