#!/bin/bash
# Capture every compared surface from the current checkout's Pacemark.app on the QA display.
# Usage: compare-capture.sh <output-directory>
set -eu
out=${1:?output directory}
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/.."
qa=Scripts/qa/pacemark-qa
export PACEMARK_QA_SESSION="antislop-compare:$out"
# Other checkouts share the one QA display; their passes hold its lock, so keep queueing.
for attempt in $(seq 1 30); do
    if "$qa" display up; then break; fi
    [[ $attempt -lt 30 ]] || exit 1
    sleep 5
done
trap '"$qa" display down || true' EXIT

launch() {
    local attempt
    for attempt in 1 2 3; do
        if "$qa" launch "$@" >/dev/null 2>"$out/launch.err"; then return 0; fi
        cat "$out/launch.err" >&2
    done
    return 1
}
shot() { # name window
    local attempt
    for attempt in 1 2 3; do
        if "$qa" shot "$out/$1-$look.png" --window "$2" 2>/dev/null; then
            "$qa" ax tree --window "$2" > "$out/$1-$look.ax.txt" 2>&1 || true
            "$qa" check --image "$out/$1-$look.png" --window "$2" > "$out/$1-$look.check.json" 2>/dev/null || true
            return 0
        fi
        sleep 0.5
    done
    echo "capture failed: $1-$look" >&2
}
bottom() { # scroll-id name window
    "$qa" ax scroll "$1" bottom >/dev/null 2>&1 || return 0
    sleep 1.5
    shot "$2" "$3"
}

for look in light dark; do
    # Popover states.
    for pair in multi:multi-4 stale:ledger-groups signin:sign-in empty:empty loading:loading \
                error:capability-failure remembered:remembered; do
        name=${pair%%:*} scenario=${pair#*:}
        launch --scenario "$scenario" --appearance "$look" --popover
        sleep 1
        shot "popover-$name" popover
    done
    launch --scenario pace-states --appearance "$look" --popover --summary-slots tightest nextReset
    sleep 1
    shot popover-pace popover
    launch --scenario multi-20 --appearance "$look" --popover --long-lists scroll
    sleep 1
    shot popover-many popover

    # Menu bar meters.
    launch --scenario pace-states --appearance "$look" --status-item
    sleep 1
    shot menubar-pace status
    launch --scenario menubar --appearance "$look" --status-item
    sleep 1
    shot menubar-crowded status

    # Every Settings pane, top and bottom.
    for pane in general appearance menuBar notifications warmUp accounts apiSpend about; do
        launch --scenario multi-4 --appearance "$look" --pane "$pane" --notification-status authorized
        "$qa" ax select-pane "$pane" --window settings >/dev/null
        sleep 0.6
        shot "settings-$pane" settings
        bottom settings.scroll "settings-$pane-bottom" settings
    done

    # Banner previews.
    for moment in usingVeryFast backOnPace beforeReset; do
        launch --scenario multi-4 --appearance "$look" --pane notifications --notification-status authorized \
            --preview-moment "$moment"
        "$qa" ax select-pane notifications --window settings >/dev/null
        sleep 0.6
        shot "banner-$moment" settings
    done
done
echo done > "$out/complete"
