#!/bin/bash
set -eu
if [[ ${1:-} != --run-pass ]]; then
    "$(dirname "$0")/../check-test-preferences.sh" --allow-qa-profile "$0" --run-pass "$@"
    touch "$1/complete"
    exit
fi
shift
usage='Usage: ui-pass.sh output-directory [--controls|--pace-colors|--pace-states|--pace-tolerance|--menu-bar-overflow|--popover-footer|--notifications-master|--pace-notifications|--banked-connected|--logo-sidebar|--always-open|--callouts|--expiring-resets|--warm-up|--ledger-states|--use-reset|--t3-codex-homes|--real-shape|--accounts-layout]'
out=${1:?$usage}
mode=${2:-}
case "$mode" in
    ''|--controls|--pace-colors|--pace-states|--pace-tolerance|--menu-bar-overflow|--popover-footer|--notifications-master|--pace-notifications|--banked-connected|--logo-sidebar|--always-open|--callouts|--expiring-resets|--warm-up|--ledger-states|--use-reset|--t3-codex-homes|--real-shape|--accounts-layout) ;;
    *) echo "$usage" >&2; exit 64 ;;
esac
mkdir -p "$out"
out=$(cd "$out" && pwd)
if [[ "$mode" == --real-shape || "$mode" == --expiring-resets ]]; then
    export PACEMARK_QA_BASELINE_DIR="${PACEMARK_QA_BASELINE_DIR:-$out/baseline}"
fi
if [[ -e "$out/index.html" || -e "$out/session.log" ]]; then
    echo "Choose a fresh output directory for this pass" >&2
    exit 1
fi
cd "$(dirname "$0")/../.."
qa=Scripts/qa/pacemark-qa
export PACEMARK_QA_SESSION="pass:$out:$$"
export PACEMARK_QA_PASS_LOG="$out/session.log"
display_up=0
finish() {
    local status=$?
    if [[ $display_up == 1 ]] && ! "$qa" display down; then
        [[ $status != 0 ]] || status=1
    fi
    if [[ $status != 0 ]]; then
        echo '<p>Partial pass. Only completed captures are listed.</p>' >> "$out/index.html"
    fi
    echo '</main>' >> "$out/index.html"
    exit "$status"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
cat > "$out/index.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>Pacemark live-window QA</title>
<style>body{font:16px system-ui}main{display:grid;grid-template-columns:repeat(auto-fit,minmax(340px,1fr))}img{width:100%}</style>
<h1>Pacemark live-window QA</h1><main>
HTML
"$qa" display up
display_up=1
checks_pass=1
can_ax=1
can_shoot=1
capture_window() {
    local error attempt
    for attempt in 1 2 3; do
        "$qa" placement >/dev/null || return
        if error=$("$qa" shot "$1" --window "$2" 2>&1); then return 0; fi
        [[ "$error" == 'QA window missing or outside display' && $attempt -lt 3 ]] || break
        # ScreenCaptureKit can see the panel a turn after AppKit marks it ready.
        sleep 0.5
    done
    echo "$error" >&2
    return 1
}
shot() {
    [[ $can_shoot == 1 ]] || return 0
    local name="$1-$look.png" window="$2" error
    shift 2
    if error=$(capture_window "$out/$name" "$window" 2>&1); then
        if [[ $can_ax == 1 ]]; then
            local status=0
            local report="$out/${name%.png}.check.json"
            # The source sheet pass checks its visible status separately from the dimmed Settings window.
            if [[ "$mode" == --popover-footer || "$mode" == --banked-connected || "$mode" == --t3-codex-homes ]]; then
                "$qa" check --window "$window" > "$report" || status=$?
            else
                "$qa" check --image "$out/$name" --window "$window" "$@" > "$report" || status=$?
            fi
            if [[ $status != 0 && $status != 2 ]]; then return "$status"; fi
            if [[ "$mode" == --popover-footer || "$mode" == --banked-connected ]]; then
                python3 Scripts/qa/popover-footer.py "$report"
            fi
            python3 Scripts/qa/report-capture.py "$out/$name" || checks_pass=0
        fi
    else
        echo "$error" >&2
        [[ "$error" == *'Screen Recording permission required'* ]] || exit 1
        can_shoot=0
        echo '<p>Screen Recording permission required. Capture stopped.</p>' >> "$out/index.html"
    fi
}
bottom() {
    [[ $can_ax == 1 ]] || return 0
    "$qa" ax scroll "$1" bottom
    # AppKit briefly flashes the overlay scrollbar after an accessibility scroll.
    sleep 2
    shot "$2-bottom" "$3"
}
launch_fixture() {
    local attempt error
    for attempt in 1 2 3; do
        if error=$("$qa" launch "$@" 2>&1); then echo "$error"; return 0; fi
        echo "$error" >&2
        [[ "$error" == *"QA child failed readiness check"* ]] || return 1
    done
    return 1
}
check_pace_limits() {
    local name="$1" green="$2" yellow="$3"
    local tree="$out/$name-$look.ax.txt"
    "$qa" ax tree --window settings > "$tree"
    grep -Eq "AXSlider general[.]paceGreenLimit .*On pace within $green $green points?$" "$tree"
    grep -Eq "AXSlider general[.]paceYellowLimit .*Warn up to $yellow $yellow points?$" "$tree"
}
pace_colors() {
    launch_fixture --scenario pace-colors --appearance "$look" --pane general
    "$qa" ax scroll settings.scroll bottom --window settings
    sleep 2
    local tree="$out/pace-colors-settings-$look.ax.txt"
    "$qa" ax tree --window settings > "$tree"
    for label in "On pace color" "Off pace color" "Far off pace color"; do
        grep -Fq "$label rgb" "$tree" || return 1
    done
    shot pace-colors-settings settings
    "$qa" ax press general.restorePaceColors --window settings
    local restored="$out/pace-colors-restored-$look.ax.txt"
    "$qa" ax tree --window settings > "$restored"
    shot pace-colors-restored settings
    launch_fixture --scenario pace-states --appearance "$look" --pane general
    "$qa" ax scroll settings.scroll bottom --window settings
    sleep 2
    local defaults="$out/pace-colors-default-$look.ax.txt"
    "$qa" ax tree --window settings > "$defaults"
    diff -u <(grep 'AXColorWell general[.]paceColor[.]' "$defaults") \
        <(grep 'AXColorWell general[.]paceColor[.]' "$restored")
    [[ $(grep -c 'AXColorWell general[.]paceColor[.]' "$restored") == 3 ]]
    if cmp -s <(grep 'AXColorWell general[.]paceColor[.]' "$tree") \
        <(grep 'AXColorWell general[.]paceColor[.]' "$restored"); then
        echo "Reset Colors left the custom swatches in place ($look)." >&2
        return 1
    fi

    launch_fixture --scenario pace-colors --appearance "$look" --popover --summary-slots tightest nextReset
    shot pace-colors-popover popover
    launch_fixture --scenario pace-colors --appearance "$look" --status-item
    shot pace-colors-menu-bar status
    launch_fixture --scenario pace-colors --appearance "$look" --pane menuBar
    shot pace-colors-menu-bar-settings settings
}
pace_tolerance() {
    launch_fixture --scenario pace-states --appearance "$look" --pane general
    check_pace_limits pace-tolerance-default 7 15
    shot pace-tolerance-default settings

    "$qa" ax increment general.paceGreenLimit --window settings
    check_pace_limits pace-tolerance-increment 8 15
    "$qa" ax decrement general.paceGreenLimit --window settings
    check_pace_limits pace-tolerance-decrement 7 15

    "$qa" ax set general.paceGreenLimit 3 --window settings
    "$qa" ax set general.paceYellowLimit 8 --window settings
    check_pace_limits pace-tolerance-custom 3 8
    shot pace-tolerance-custom settings

    "$qa" ax set general.paceGreenLimit 30 --window settings
    check_pace_limits pace-tolerance-green-crossover 30 30
    "$qa" ax set general.paceYellowLimit 50 --window settings
    check_pace_limits pace-tolerance-maximum 30 50
    shot pace-tolerance-maximum settings

    "$qa" ax set general.paceYellowLimit 2 --window settings
    check_pace_limits pace-tolerance-yellow-crossover 2 2
    "$qa" ax press general.resetPaceTolerance --window settings
    check_pace_limits pace-tolerance-reset 7 15

}

pace_sides() {
    local tree="$out/pace-sides-$look.ax.txt" linked_tree="$out/pace-sides-linked-$look.ax.txt"
    local below_rgb above_rgb
    launch_fixture --scenario pace-states --appearance "$look" --pane general
    "$qa" ax scroll settings.scroll bottom --window settings
    sleep 2
    "$qa" ax tree --window settings > "$linked_tree"
    grep -Eq 'AXColorWell general[.]paceColor[.]onPace +On pace color rgb ' "$linked_tree"
    [[ $(grep -c 'AXColorWell general[.]paceColor[.]' "$linked_tree") == 3 ]]
    shot pace-sides-linked settings

    launch_fixture --scenario pace-sides --appearance "$look" --pane general
    "$qa" ax scroll settings.scroll 0.9 --window settings
    sleep 2
    "$qa" ax tree --window settings > "$tree"
    grep -Eq 'AXSlider general[.]paceGreenLimit[.]below .*Below pace, on pace within 6 6 points$' "$tree"
    grep -Eq 'AXSlider general[.]paceYellowLimit[.]below .*Below pace, warn up to 18 18 points$' "$tree"
    grep -Eq 'AXSlider general[.]paceGreenLimit[.]above .*Above pace, on pace within 12 12 points$' "$tree"
    grep -Eq 'AXSlider general[.]paceYellowLimit[.]above .*Above pace, warn up to 25 25 points$' "$tree"
    for label in 'Below pace, on pace color' 'Below pace, off pace color' 'Below pace, far off pace color' \
                 'Above pace, on pace color' 'Above pace, off pace color' 'Above pace, far off pace color'; do
        grep -Fq "$label rgb" "$tree"
    done
    awk '
        BEGIN { split("onPaceBelow below farBelow onPaceAbove above farAbove", expected) }
        /AXCheckBox .*Same on both sides/ { toggle = NR }
        /AXSlider general[.]paceGreenLimit[.]below / { below = NR }
        /AXSlider general[.]paceGreenLimit[.]above / { above = NR }
        /AXColorWell general[.]paceColor[.]/ {
            if ($2 != "general.paceColor." expected[++wells]) exit 1
            order[wells] = NR
        }
        /Halfway through a cycle/ { diagram = NR }
        END { exit !(wells == 6 && toggle && toggle < below && below < order[1] &&
                     order[3] < above && above < order[4] && order[6] < diagram) }
    ' "$tree"
    below_rgb=$(sed -n 's/^.*Below pace, on pace color \(rgb .*\)$/\1/p' "$tree")
    above_rgb=$(sed -n 's/^.*Above pace, on pace color \(rgb .*\)$/\1/p' "$tree")
    [[ -n "$below_rgb" && -n "$above_rgb" && "$below_rgb" != "$above_rgb" ]]
    shot pace-sides-unlinked settings
    "$qa" ax set general.paceGreenLimit.above 9 --window settings
    "$qa" ax set general.paceYellowLimit.above 18 --window settings
    "$qa" ax press 'Same on both sides' --window settings
    check_pace_limits pace-sides-relinked 6 18
    grep -Fq "On pace color $below_rgb" "$out/pace-sides-relinked-$look.ax.txt"
    for step in 7 8 9 10; do
        "$qa" ax set general.paceGreenLimit "$step" --window settings
    done
    check_pace_limits pace-sides-linked-edit 10 18
    "$qa" ax press 'Same on both sides' --window settings
    "$qa" ax tree --window settings > "$out/pace-sides-unlinked-again-$look.ax.txt"
    grep -Eq 'AXSlider general[.]paceGreenLimit[.]above .*Above pace, on pace within 9 9 points$' \
        "$out/pace-sides-unlinked-again-$look.ax.txt"
    grep -Fq "Below pace, on pace color $below_rgb" "$out/pace-sides-unlinked-again-$look.ax.txt"
    grep -Fq "Above pace, on pace color $above_rgb" "$out/pace-sides-unlinked-again-$look.ax.txt"
    "$qa" ax press general.resetPaceTolerance --window settings
    check_pace_limits pace-sides-reset-tolerance 7 15
    "$qa" ax press 'Same on both sides' --window settings
    "$qa" ax press general.restorePaceColors --window settings
    check_pace_limits pace-sides-reset-colors 7 15

    launch_fixture --scenario pace-sides --appearance "$look" --popover --summary-slots tightest nextReset
    shot pace-sides-popover popover
    launch_fixture --scenario pace-sides --appearance "$look" --status-item
    shot pace-sides-menu-bar status
}
# R7 (PR #9 fix round 3): OpenCode's rolling 5-hour window has no pace tier. Its row reads
# percent and reset only and draws no pace tick (fixed severity bands); the weekly and
# monthly rows keep theirs.
rolling_meter() {
    local tree="$out/opencode-rolling-$look.ax.txt" readings remaining
    launch_fixture --scenario opencode-limited --appearance "$look" --popover
    "$qa" ax tree --window popover > "$tree"

    # Both accounts' quota windows are already visible in the OpenCode card.
    readings=$(awk '
        $2 == "popover.card.opencode#0" { card_indent = match($0, /[^ ]/); next }
        card_indent && match($0, /[^ ]/) <= card_indent { exit }
        card_indent { print }
    ' "$tree")
    for remaining in 82 78; do
        if ! grep -Eq "rolling window, $remaining percent left, resets in [^,]+$" <<< "$readings"; then
            echo "Expected OpenCode's $remaining% rolling reading with a reset and no pace tier in $tree" >&2
            return 1
        fi
    done
    grep -Fq '53 percent left, on pace,' <<< "$readings"
    shot opencode-rolling popover

    launch_fixture --scenario opencode-limited --appearance "$look" --popover --tip-prefix 'Rolling 5-hour window'
    sleep 1
    shot opencode-rolling-tip popover
}
pace_states() {
    launch_fixture --scenario pace-states --appearance "$look" --popover --summary-slots tightest nextReset
    "$qa" ax tree --window popover > "$out/pace-states-popover-$look.ax.txt"
    shot pace-states-popover popover
    launch_fixture --scenario pace-states --appearance "$look" --status-item
    "$qa" ax tree --window status > "$out/pace-states-status-$look.ax.txt"
    shot pace-states-status status
    launch_fixture --scenario pace-states --appearance "$look" --increase-contrast --popover --summary-slots tightest nextReset
    shot pace-states-ic-popover popover
    launch_fixture --scenario pace-states --appearance "$look" --increase-contrast --status-item
    shot pace-states-ic-status status
    launch_fixture --scenario pace-states --appearance "$look" --pace-status-comparison
    shot pace-states-status-red popover
    for pane in general menuBar appearance; do
        launch_fixture --scenario pace-states --appearance "$look" --pane "$pane"
        "$qa" ax select-pane "$pane" --window settings
        sleep 0.3
        shot "pace-states-$pane" settings
        if [[ "$pane" == general ]]; then
            "$qa" ax set general.paceGreenLimit 3 --window settings
            "$qa" ax set general.paceYellowLimit 8 --window settings
            "$qa" ax tree --window settings > "$out/pace-states-general-custom-$look.ax.txt"
            grep -Fq '47–53% left is on pace.' "$out/pace-states-general-custom-$look.ax.txt"
            shot "pace-states-general-custom" settings
            "$qa" ax press general.resetPaceTolerance --window settings
            "$qa" ax tree --window settings > "$out/pace-states-general-reset-$look.ax.txt"
            grep -Fq '43–57% left is on pace.' "$out/pace-states-general-reset-$look.ax.txt"
        else
            bottom settings.scroll "pace-states-$pane" settings
        fi
    done

    # Match the names and fixture settings in the approved baseline for changed surfaces.
    launch_fixture --scenario single-account --appearance "$look" --popover
    shot single-account popover
    for pane in general menuBar appearance; do
        launch_fixture --scenario multi-20 --appearance "$look" --pane "$pane"
        "$qa" ax select-pane "$pane" --window settings
        sleep 0.3
        shot "$pane-top" settings
    done
}
menu_bar_overflow() {
    launch_fixture --scenario menubar --appearance "$look" --pane menuBar --menu-bar-overflow
    shot overflow-full status
    "$qa" ax press "Fit only the compact meter" --window status
    sleep 1.3
    shot overflow-compact status
    shot overflow-compact-settings settings
    "$qa" ax tree --window settings > "$out/overflow-compact-$look.ax.txt"
    grep -Fq 'Tightest meter · limited space' "$out/overflow-compact-$look.ax.txt"
    grep -Fiq 'Selected 13' "$out/overflow-compact-$look.ax.txt"

    "$qa" ax press "Hide all meters" --window status
    sleep 0.8
    shot overflow-hidden-settings settings
    "$qa" ax tree --window settings > "$out/overflow-hidden-$look.ax.txt"
    grep -Fq 'Meters hidden by macOS' "$out/overflow-hidden-$look.ax.txt"
    grep -Fq 'macOS hid the meters. The tightest meter returns when it fits.' "$out/overflow-hidden-$look.ax.txt"
    "$qa" ax press menuBar.showFewerMeters --window settings
    shot overflow-shortcut settings

    "$qa" ax press "Restore room" --window status
    sleep 3.5
    shot overflow-restored status
    "$qa" ax tree --window settings > "$out/overflow-restored-$look.ax.txt"
    if grep -Fq 'menuBar.showFewerMeters' "$out/overflow-restored-$look.ax.txt"; then return 1; fi
    grep -Fiq 'In menu bar 13' "$out/overflow-restored-$look.ax.txt"
    python3 - "$out" "$look" <<'PYQA'
import json
from pathlib import Path
import sys

directory, appearance = Path(sys.argv[1]), sys.argv[2]

def elements(capture):
    return json.loads((directory / f"overflow-{capture}-{appearance}.check.json").read_text())["geometry"]

def image(capture):
    return next(row for row in elements(capture) if row["role"] == "AXImage")

before, compact, after = (image(capture) for capture in ("full", "compact", "restored"))
assert before["w"] > 180 and compact["w"] < before["w"] / 4
assert before["w"] == after["w"] and before["title"] == after["title"]
assert len(compact["title"]) < len(before["title"])
assert any(reading.startswith("Grok") and reading.endswith(", signed out")
           for reading in before["title"].split(". "))
assert all(row["title"].endswith("Account sign-in required") for row in (before, compact))

def mode_y(capture):
    return next(row["y"] for row in elements(capture) if row["id"] == "menuBar.mode")

assert mode_y("shortcut") < mode_y("hidden-settings") - 100

rows = elements("shortcut")
meters = next(row for row in rows if row["role"] == "AXHeading" and row["title"].lower() == "meters")
while meters["id"] != "pds.card":
    assert meters["parent"] >= 0
    meters = rows[meters["parent"]]
assert 16 <= meters["y"] <= 24.5, meters["y"]
PYQA
}
popover_footer() {
    local layout layout_mode scenario lists status
    for layout in ledger standard compact; do
        for layout_mode in single columns scroll; do
            scenario=multi-20
            lists=columns
            if [[ "$layout_mode" == single ]]; then scenario=single-account; fi
            if [[ "$layout_mode" == scroll ]]; then lists=scroll; fi
            launch_fixture --scenario "$scenario" --appearance "$look" --popover --account-layout "$layout" --long-lists "$lists"
            shot "footer-$layout-$layout_mode" popover
            if [[ "$layout-$layout_mode" == ledger-single ]]; then
                "$qa" ax press popover.footer.settings --window popover
                if status=$("$qa" ax tree --window popover 2>&1); then
                    echo 'The popover stayed open after pressing Settings' >&2
                    return 1
                fi
                if [[ "$status" != 'QA window unavailable' ]]; then
                    echo "$status" >&2
                    return 1
                fi
            fi
            if [[ "$layout_mode" == columns ]]; then
                "$qa" ax press popover.footer.refresh --window popover
                # Give the phase transition time to paint before ScreenCaptureKit reads it.
                sleep 0.25
                shot "footer-$layout-columns-refreshing" popover
            fi
        done
        launch_fixture --scenario multi-20 --appearance "$look" --popover --account-layout "$layout" --long-lists scroll --short-popover
        shot "footer-$layout-short" popover
        launch_fixture --scenario popover-setup --appearance "$look" --popover --account-layout "$layout"
        shot "footer-$layout-setup" popover
        launch_fixture --scenario popover-setup --appearance "$look" --popover --account-layout "$layout" --short-popover
        shot "footer-$layout-setup-short" popover
        if [[ "$layout" == ledger ]]; then
            bottom popover.cards "footer-$layout-setup-short" popover
        fi
    done
    for scenario in banked-resets banked-names banked-columns remembered; do
        launch_fixture --scenario "$scenario" --appearance "$look" --popover
        shot "footer-banked-${scenario#banked-}" popover
    done
}
# L1 (PR #11 fix round 1): `! grep` does not fail a script under `set -e`, so a forbidden
# match fails explicitly.
forbid() {
    if grep -Fq "$1" "$2"; then
        echo "Forbidden text '$1' found in $2" >&2
        exit 1
    fi
}
notifications_master() {
    local tree="$out/notifications-$look.ax.txt"
    launch_fixture --scenario menubar --appearance "$look" --pane notifications
    "$qa" ax tree --window settings > "$tree"
    grep -Eq 'AXCheckBox +Allow notifications 1$' "$tree"
    grep -F 'notifications.examples' "$tree" | grep -Fq 'Show Examples'
    grep -Fq 'Plays each alert under your menu bar.' "$tree"
    grep -Fq 'Account sign-outs' "$tree"
    grep -Fq 'Warn when clearly off pace' "$tree"
    grep -Fq 'Celebrate good pace' "$tree"
    grep -Fq 'Remind me before unused usage resets' "$tree"
    grep -Fq 'Tell me when Codex banks a new reset' "$tree"
    grep -Fq 'Billing periods' "$tree"
    forbid 'Alert style' "$tree"
    shot notifications settings

    "$qa" ax press 'Allow notifications' --window settings
    sleep 1
    tree="$out/notifications-master-off-$look.ax.txt"
    "$qa" ax tree --window settings > "$tree"
    grep -Eq 'AXCheckBox +Allow notifications 0$' "$tree"
    grep -F 'notifications.examples' "$tree" | grep -Fq 'Show Examples'
    local hidden
    for hidden in notifications.signOut notifications.paceWarnings notifications.paceUnderPace notifications.pacePraise \
        notifications.unusedReset notifications.bankedResets 'Account activity' 'Applies to'; do
        forbid "$hidden" "$tree"
    done
    shot notifications-master-off settings

    "$qa" ax press 'Allow notifications' --window settings
    sleep 1
    "$qa" ax tree --window settings > "$tree.reenabled"
    grep -Eq 'AXCheckBox +Allow notifications 1$' "$tree.reenabled"
    grep -Fq 'Account sign-outs' "$tree.reenabled"
}

pace_notifications() {
    notifications_master
    launch_fixture --scenario multi-20 --appearance "$look" --pane notifications --reminders-expanded
    local tree="$out/notifications-reminders-$look.ax.txt"
    "$qa" ax tree --window settings > "$tree"
    grep -Fq '3 reminders' "$tree"
    grep -Fq 'Add Reminder' "$tree"
    grep -Fq '% or more is left' "$tree"
    bottom settings.scroll notifications-reminders settings
}

callout_examples() {
    # Start from Settings with the master off. Drive the real callout's AX action.
    "$qa" ax press 'Allow notifications' --window settings
    "$qa" ax press notifications.examples --window settings
    local example tree spoken attempt
    for example in weekly five-hour under-pace; do
        tree="$out/example-$example-$look.ax.txt"
        case "$example" in
            weekly) spoken='Weekly runs out in about 1 day 22 hours' ;;
            five-hour) spoken='5 hours runs out in about 2 hours 10 minutes' ;;
            under-pace) spoken='Weekly: 99% left, half the week gone' ;;
        esac
        for attempt in 1 2 3 4 5; do
            if "$qa" ax tree --window callout > "$tree" 2>/dev/null \
                && grep -F 'callout.content' "$tree" | grep -Fq "$spoken"; then break; fi
            sleep 0.2
        done
        grep -F 'callout.content' "$tree" | grep -Fq "$spoken"
        capture_window "$out/example-$example-$look.png" callout
        printf '<figure><img src="example-%s-%s.png" alt=""><figcaption>%s example</figcaption></figure>\n' \
            "$example" "$look" "$example" >> "$out/index.html"
        if [[ "$example" != under-pace ]]; then
            "$qa" ax action callout.content 'Skip Example' --window callout
        fi
    done
    "$qa" ax tree --window settings > "$out/example-running-$look.ax.txt"
    grep -F 'notifications.examples' "$out/example-running-$look.ax.txt" | grep -Fq 'Stop Examples'
    "$qa" ax press notifications.examples --window settings
    "$qa" ax tree --window settings > "$out/example-stopped-$look.ax.txt"
    grep -F 'notifications.examples' "$out/example-stopped-$look.ax.txt" | grep -Fq 'Show Examples'
    local status
    if status=$("$qa" ax tree --window callout 2>&1); then
        echo "An example stayed visible after stopping playback" >&2
        exit 1
    fi
    [[ "$status" == 'QA window unavailable' ]]
}
always_open() {
    local fable='popoverSettings.show.claude/primary.other:Weekly (Fable)'
    local tree
    launch_fixture --scenario popover-windows --appearance "$look" --popover
    tree="$out/always-open-default-$look.ax.txt"
    "$qa" ax tree --window popover > "$tree"
    grep -Fq 'Fable' "$tree"
    grep -Fq '100 account' "$tree"
    grep -Fq '200 account' "$tree"
    [[ $(grep -c 'AXStaticText ledger.account.detailLabel   5h$' "$tree") == 2 ]]
    [[ $(grep -c 'AXStaticText    Weekly$' "$tree") == 2 ]]
    forbid 'Shows all quota windows' "$tree"
    shot always-open-default popover

    launch_fixture --scenario popover-windows --appearance "$look" --popover --minimum-popover-height
    shot always-open-minimum popover
    bottom popover.cards always-open-minimum popover
    "$qa" ax tree --window popover > "$out/always-open-minimum-$look.ax.txt"
    python3 - "$out" "$look" <<'PYTHON'
import json
from pathlib import Path
import sys

root, look = Path(sys.argv[1]), sys.argv[2]
def size(name):
    geometry = json.loads((root / f"always-open-{name}-{look}.check.json").read_text())["geometry"]
    return geometry[0]["w"], geometry[0]["h"]

width, height = size("default")
assert height > 300, (look, height)
assert size("minimum") == size("minimum-bottom") == (width, 300)
PYTHON

    launch_fixture --scenario popover-windows --appearance "$look" --popover --popover-hidden-windows fable
    tree="$out/always-open-fable-hidden-$look.ax.txt"
    "$qa" ax tree --window popover > "$tree"
    forbid 'Fable' "$tree"
    [[ $(grep -c 'AXStaticText    5h$' "$tree") == 2 ]]
    shot always-open-fable-hidden popover

    launch_fixture --scenario popover-windows --appearance "$look" --popover --popover-hidden-windows claude
    tree="$out/always-open-claude-hidden-$look.ax.txt"
    "$qa" ax tree --window popover > "$tree"
    forbid 'Fable' "$tree"
    grep -Fq 'Limits hidden' "$tree"
    [[ $(grep -c 'AXStaticText ledger.account.detailLabel   5h$' "$tree") == 1 ]]
    shot always-open-claude-hidden popover

    launch_fixture --scenario popover-windows --appearance "$look" --popover --popover-hidden-windows codex-main
    tree="$out/always-open-codex-main-hidden-$look.ax.txt"
    "$qa" ax tree --window popover > "$tree"
    grep -Fq '100 account' "$tree"
    grep -Fq 'Limit hidden' "$tree"
    shot always-open-codex-main-hidden popover

    launch_fixture --scenario popover-windows --appearance "$look" --pane appearance
    bottom settings.scroll always-open-settings settings
    tree="$out/always-open-settings-$look.ax.txt"
    "$qa" ax tree --window settings > "$tree"
    [[ $(grep -c 'AXCheckBox popoverSettings.show.* 1$' "$tree") == 7 ]]
    grep -Fq 'pds.cell.text.account  Claude, Main' "$tree"
    grep -Fq 'pds.cell.text.account  Antigravity, Main' "$tree"
    grep -F "$fable" "$tree" | grep -Eq ' 1$'
    "$qa" ax press "$fable" --window settings
    "$qa" ax tree --window settings > "$tree"
    grep -F "$fable" "$tree" | grep -Eq ' 0$'
    shot always-open-settings-fable-hidden settings
}
warm_up() {
    local tree="$out/warmUp-selection-$look.ax.txt"
    launch_fixture --scenario menubar --appearance "$look" --pane warmUp
    shot warmUp-disabled settings
    "$qa" ax press 'Warm up idle limits' --window settings
    # The native switch continues its spring animation after AXPress returns.
    sleep 2
    "$qa" ax tree --window settings > "$tree"
    grep -Eq 'AXRadioButton +Any time 1$' "$tree"
    shot warmUp-enabled-any-time settings
    "$qa" ax press 'Set hours' --window settings
    sleep 0.4
    shot warmUp-enabled-set-hours settings
    "$qa" ax press 'Any time' --window settings
    sleep 0.4
    "$qa" ax tree --window settings >> "$tree"
    forbid 'AXDateTimeArea' "$tree"

    launch_fixture --scenario menubar --appearance "$look" --pane warmUp --twelve-hour --minimum-settings-size
    "$qa" ax press 'Warm up idle limits' --window settings
    sleep 2
    "$qa" ax press 'Set hours' --window settings
    sleep 0.4
    shot warmUp-twelve-hour settings
}
ledger_popovers() {
    local scene
    for scene in multi-mixed sign-in capability-failure window-unavailable ledger-single-detail; do
        launch_fixture --scenario "$scene" --appearance "$look" --popover
        shot "$scene" popover
    done
    launch_fixture --scenario empty --appearance "$look" --popover
    shot empty popover --expect-no-cards
}
unavailable_settings() {
    local pane
    for pane in accounts menuBar; do
        launch_fixture --scenario capability-failure --appearance "$look" --pane "$pane"
        shot "$pane-unavailable" settings
    done
    launch_fixture --scenario spend-states --appearance "$look" --pane apiSpend
    shot apiSpend-unavailable settings
    launch_fixture --scenario banked-resets --appearance "$look" --pane expiringResets
    "$qa" ax press 'Use resets before they expire' --window settings
    sleep 2
    shot expiringResets-enabled settings
}
ledger_states() {
    local pane
    ledger_popovers
    for pane in general menuBar; do
        launch_fixture --scenario multi-20 --appearance "$look" --pane "$pane"
        shot "$pane-top" settings
    done
}
controls() {
    local tree="$out/controls-$look.ax.txt"
    launch_controls_pane general pace-states --key
    "$qa" ax scroll settings.scroll bottom --window settings
    sleep 1
    "$qa" ax tree --window settings > "$tree"
    grep -Eq 'AXTextField general[.]refreshInterval .* 1$' "$tree"
    forbid 'general.forgetHistory' "$tree"
    forbid 'Usage history is kept' "$tree"
    shot general-controls settings
    "$qa" ax increment general.refreshInterval.stepper --window settings
    "$qa" ax tree --window settings > "$tree"
    grep -Eq 'AXTextField general[.]refreshInterval .* 2$' "$tree"
    launch_controls_pane menuBar single-account --labels off
    "$qa" ax press menuBar.advanced --window settings
    sleep 0.4
    "$qa" ax scroll settings.scroll bottom --window settings
    sleep 1
    "$qa" ax tree --window settings > "$tree"
    grep -Fq 'AXSlider menuBar.iconSize' "$tree"
    grep -Fq 'AXSlider menuBar.strokeWidth' "$tree"
    grep -Fq 'AXSlider menuBar.logoScale' "$tree"
    shot menu-bar-style-advanced settings
    "$qa" ax increment menuBar.strokeWidth --window settings
    "$qa" ax increment menuBar.logoScale --window settings
    sleep 0.4
    "$qa" ax tree --window settings > "$tree"
    grep -Eq 'AXSlider menuBar[.]strokeWidth .* 2 ' "$tree"
    grep -Eq 'AXSlider menuBar[.]logoScale .* 2 ' "$tree"

    launch_controls_pane warmUp menubar --paused-controls
    "$qa" ax press 'Warm up idle limits' --window settings
    sleep 0.4
    "$qa" ax tree --window settings > "$tree"
    grep -Fq 'Warm-up is paused' "$tree"
    shot status-warm-up settings

    launch_controls_pane expiringResets banked-resets --paused-controls
    "$qa" ax tree --window settings > "$tree"
    grep -Fq 'Turned off in Accounts.' "$tree"
    shot status-expiring-resets settings

    launch_controls_pane apiSpend spend-states --key
    "$qa" ax press 'Remove Key' --window settings
    check_remove_confirmation remove-key "Remove this key?" "Anthropic admin key saved"
    # Measure the status at the fixture's usual inactive appearance, with no sheet transition.
    launch_controls_pane apiSpend spend-states
    "$qa" ax press 'Remove Key' --window settings
    "$qa" ax press 'Remove Anthropic Key' --window settings
    sleep 0.4
    "$qa" ax tree --window settings > "$tree"
    grep -Fq 'Couldn’t delete' "$tree"
    shot status-api-key settings

    launch_controls_pane accounts menubar --key
    "$qa" ax press 'Actions for WORK' --window settings
    "$qa" ax press 'Sign Out and Stop Tracking' --window settings
    check_remove_confirmation remove-account "Sign out and stop tracking this account?" "Actions for WORK"

    launch_fixture --scenario pace-states --appearance "$look" --pane general --key --built-in-reset-alert
    "$qa" ax tree --window settings > "$tree"
    grep -Fq 'Sign out and set up again?' "$tree"
    capture_window "$out/built-in-reset-alert-$look.png" settings-confirmation
    printf '<figure><img src="built-in-reset-alert-%s.png"><figcaption>OpenCode confirmation, %s</figcaption></figure>\n' "$look" "$look" >> "$out/index.html"
    local cancellations
    cancellations=$(grep -Fc 'QA reset cancelled' "$PACEMARK_QA_PASS_LOG" || true)
    "$qa" key return
    sleep 0.8
    "$qa" ax tree --window settings > "$out/built-in-reset-return-$look.ax.txt"
    if ! grep -Fq 'Sign out and set up again?' "$out/built-in-reset-return-$look.ax.txt"; then
        cancellations=$((cancellations + 1))
        [[ $(grep -Fc 'QA reset cancelled' "$PACEMARK_QA_PASS_LOG" || true) == "$cancellations" ]]
        launch_fixture --scenario pace-states --appearance "$look" --pane general --key --built-in-reset-alert
    fi
    "$qa" key escape
    sleep 0.8
    "$qa" ax tree --window settings > "$out/built-in-reset-escape-$look.ax.txt"
    forbid 'Sign out and set up again?' "$out/built-in-reset-escape-$look.ax.txt"
    [[ $(grep -Fc 'QA reset cancelled' "$PACEMARK_QA_PASS_LOG" || true) == "$((cancellations + 1))" ]]
    forbid 'QA reset confirmed' "$PACEMARK_QA_PASS_LOG"
}
launch_controls_pane() {
    local pane=$1 scenario=$2
    shift 2
    launch_fixture --scenario "$scenario" --appearance "$look" --pane "$pane" "$@"
    "$qa" ax select-pane "$pane" --window settings
    sleep 0.4
}
check_remove_confirmation() {
    local name=$1 title=$2 retained=$3
    local tree="$out/$name-$look.ax.txt" dismissed="$out/$name-$look-after-escape.ax.txt" attempt
    sleep 0.4
    "$qa" ax tree --window settings > "$tree"
    grep -Fq "$title" "$tree"
    "$qa" key return
    sleep 0.8
    "$qa" ax tree --window settings > "$tree"
    if grep -Fq "$title" "$tree"; then
        "$qa" key escape
    fi
    # A closing sheet can briefly leave the window with no accessibility children.
    for attempt in 1 2 3; do
        sleep 0.5
        "$qa" ax tree --window settings > "$dismissed"
        if grep -Fq "$retained" "$dismissed" && ! grep -Fq "$title" "$dismissed"; then
            forbid 'Couldn’t delete' "$dismissed"
            return 0
        fi
    done
    echo "The $name fixture did not return to its previous state after Return and Escape." >&2
    return 1
}
capture_accounts_layout() {
    local name=$1 status=0
    "$qa" placement
    capture_window "$out/$name.png" settings
    "$qa" check --accounts --window settings > "$out/$name.check.json" || status=$?
    if [[ $status != 0 && $status != 2 ]]; then return "$status"; fi
    printf '<figure><img src="%s.png" alt="%s"><figcaption>%s</figcaption></figure>\n' \
        "$name" "$name" "$name" >> "$out/index.html"
}
accounts_layout() {
    local width source name position
    local -a size_flags
    for width in 800 720; do
        size_flags=()
        if [[ $width == 720 ]]; then size_flags+=(--minimum-settings-size); fi
        for source in t3 separate; do
            launch_fixture --scenario menubar --appearance "$look" --pane accounts --real-shape \
                --accounts-layout "$source" ${size_flags[@]+"${size_flags[@]}"}
            name="$look-$width-$source"
            capture_accounts_layout "$name-top"
            for position in 0.33 0.66 bottom; do
                "$qa" ax scroll settings.scroll "$position" --window settings
                sleep 0.4
                capture_accounts_layout "$name-$position"
            done
            "$qa" ax scroll settings.scroll top --window settings
            sleep 0.4
            "$qa" ax press 'Add Codex source' --window settings
            sleep 0.5
            "$qa" ax tree --window settings | grep -F 'Add a Codex source'
            capture_accounts_layout "$name-add-source"
            python3 Scripts/qa/accounts-layout.py "$out" "$name" "$width" "$source" || checks_pass=0
        done
    done
    launch_fixture --scenario single-account --appearance "$look" --pane accounts
    "$qa" ax press 'Add Claude source' --window settings
    sleep 0.5
    local tree="$out/$look-claude-add-source.ax.txt"
    "$qa" ax tree --window settings > "$tree"
    grep -Fq 'Add a Claude source' "$tree"
    grep -Fq 'Cancel' "$tree"
    capture_accounts_layout "$look-claude-add-source"
    "$qa" ax press accounts.source.existingCLI --window settings
    sleep 0.4
    local cli_tree="$out/$look-claude-existing-cli.ax.txt"
    "$qa" ax tree --window settings > "$cli_tree"
    grep -Fq 'Existing CLI · Claude' "$cli_tree"
    grep -Fq 'Done' "$cli_tree"
    capture_accounts_layout "$look-claude-existing-cli"
    python3 Scripts/qa/accounts-layout.py "$out" "$look-claude" 800 claude || checks_pass=0
    "$qa" ax press accounts.source.back --window settings
    sleep 0.4
    "$qa" ax tree --window settings | grep -F 'Add a Claude source'
    "$qa" ax press accounts.source.cancel --window settings
    sleep 0.5
    "$qa" ax tree --window settings > "$out/$look-claude-closed.ax.txt"
    forbid 'Add a Claude source' "$out/$look-claude-closed.ax.txt"
}
for look in light dark; do
    if [[ "$mode" == --accounts-layout ]]; then
        accounts_layout
        continue
    fi
    if [[ "$mode" == --controls ]]; then
        controls
        continue
    fi
    if [[ "$mode" == --real-shape ]]; then
        launch_fixture --scenario menubar --appearance "$look" --popover --real-shape
        tree="$out/popover-$look.ax.txt"
        "$qa" ax tree --window popover > "$tree"
        grep -Fq 'Studio' "$tree"
        grep -Fq '100 account' "$tree"
        grep -Fq '200 account' "$tree"
        forbid '\(T3 Code\)|Local|needs? sign-in' "$tree"
        [[ $(grep -c 'AXButton ledger.bankedResets .*Use a reset, 3 left' "$tree") -ge 3 ]]
        shot real-shape-popover popover

        launch_fixture --scenario menubar --appearance "$look" --pane accounts --real-shape
        tree="$out/accounts-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        grep -Fq 'View sources for 100 (T3 Code)' "$tree"
        grep -Fq 'Account name for 200 (T3 Code)' "$tree"
        grep -Fq 'Off in T3' "$tree"
        grep -Fq 'Sign In for Local (T3 Code)' "$tree"
        forbid 'Account name for CLI|Account name for Local' "$tree"
        shot real-shape-accounts settings

        "$qa" ax press accounts.codex.mergedSources --window settings
        sleep 0.5
        tree="$out/merged-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        grep -Fq 'Sources for 100 (T3 Code)' "$tree"
        grep -Fq '~/.codex-t3/pro100' "$tree"
        grep -Eq 'AXStaticText +CLI$' "$tree"
        capture_window "$out/merged-$look.png" settings
        printf '<figure><img src="merged-%s.png" alt="Merged Codex sources"><figcaption>Merged sources (%s)</figcaption></figure>\n' \
            "$look" "$look" >> "$out/index.html"
        "$qa" ax press accounts.codex.detailDone --window settings

        "$qa" ax press 'Add Codex source' --window settings
        sleep 0.5
        tree="$out/add-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        grep -Fq 'Add a Codex source' "$tree"
        grep -F 'accounts.codex.sheet.signIn' "$tree" | grep -Fq 'Sign In for Local (T3 Code)'
        capture_window "$out/add-$look.png" settings
        printf '<figure><img src="add-%s.png" alt="Add a Codex source"><figcaption>Add or sign in (%s)</figcaption></figure>\n' \
            "$look" "$look" >> "$out/index.html"

        "$qa" ax press accounts.codex.sheet.add --window settings
        "$qa" ax press accounts.codex.sourceDone --window settings
        "$qa" ax tree --window settings > "$out/added-$look.ax.txt"
        grep -Fq 'Account name for Local (T3 Code)' "$out/added-$look.ax.txt"
        grep -Fq 'Sign In for Local (T3 Code)' "$out/added-$look.ax.txt"
        continue
    fi
    if [[ "$mode" == --t3-codex-homes ]]; then
        launch_fixture --scenario single-account --appearance "$look" --pane accounts --t3-codex-homes
        tree="$out/t3-codex-homes-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        grep -Fq 'Account name for 100 (T3 Code)' "$tree"
        grep -Fq 'Account name for 200 (T3 Code)' "$tree"
        grep -Fq 'Off in T3' "$tree"
        grep -Fq 'Sign In for Local (T3 Code)' "$tree"
        shot t3-codex-homes settings
        Tools/PacemarkQA/.build/debug/PacemarkQA words-fast "$out/t3-codex-homes-$look.png" | python3 -c '
import json
import sys

words = " ".join(word["text"] for word in json.load(sys.stdin))
for status in ("Off in T3", "Signed out"):
    if status not in words:
        sys.exit(f"The screenshot is missing the {status} status.")
'
        launch_fixture --scenario single-account --appearance "$look" --popover --t3-codex-homes
        tree="$out/t3-codex-popover-$look.ax.txt"
        "$qa" ax tree --window popover > "$tree"
        grep -Fq 'Weekly' "$tree"
        if grep -Eq 'Local|needs? sign-in' "$tree"; then
            echo 'The untracked T3 login appeared in the popover.' >&2
            exit 1
        fi
        continue
    fi
    if [[ "$mode" == --warm-up ]]; then
        warm_up
        continue
    fi
    if [[ "$mode" == --ledger-states ]]; then
        ledger_states
        continue
    fi
    if [[ "$mode" == --callouts ]]; then
        poses=(weekly)
        if [[ "$look" == light ]]; then poses+=(banked signed-out); fi
        for pose in "${poses[@]}"; do
            scenario=menubar
            case "$pose" in
                weekly) spoken='Weekly runs out in about 1 day 22 hours' ;;
                banked) spoken='Banked a reset, 2 now' ;;
                signed-out) scenario=sign-in; spoken='Signed out, sign in again' ;;
            esac
            launch_fixture --scenario "$scenario" --appearance "$look" --callout "$pose"
            name="callout-$pose-$look"
            capture_window "$out/$name.png" callout
            printf '<figure><img src="%s.png" alt=""><figcaption>%s</figcaption></figure>\n' "$name" "$name" >> "$out/index.html"
            tree="$out/$name.ax.txt"
            "$qa" ax tree --window callout > "$tree"
            [[ $(grep -c 'AXStaticText' "$tree") == 1 ]]
            grep -F 'callout.content' "$tree" | grep -Fq "$spoken"
            forbid 'AXButton' "$tree"
            "$qa" ax action callout.content 'Dismiss Alert' --window callout
            sleep 0.25
            if status=$("$qa" ax tree --window callout 2>&1); then
                echo "The callout stayed visible after dismissal" >&2
                exit 1
            fi
            [[ "$status" == 'QA window unavailable' ]]
        done
        notifications_master
        callout_examples
        continue
    fi
    if [[ "$mode" == --expiring-resets ]]; then
        launch_fixture --scenario banked-resets --appearance "$look" --pane expiringResets
        tree="$out/expiring-resets-off-$look.ax.txt"
        "$qa" ax press expiringResets.inventory.primary --window settings
        # AX exposes the expanded rows before the native disclosure finishes revealing them.
        sleep 0.4
        "$qa" ax tree --window settings > "$tree"
        grep -F 'AXCheckBox' "$tree" | grep -Fq 'Use resets before they expire 0'
        forbid 'expiringResets.leadTime' "$tree"
        forbid 'Next attempt' "$tree"
        grep -Fq 'Codex, 4 accounts' "$tree"
        grep -Fq '12 banked resets · Expiry not available yet' "$tree"
        grep -Fq 'No banked resets' "$tree"
        [[ $(grep -c 'AXStaticText .*Expires in [0-9]' "$tree") == 4 ]]
        shot expiring-resets-off settings
        "$qa" ax press 'Use resets before they expire' --window settings
        sleep 2
        tree="$out/expiring-resets-on-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        grep -Fq '10 minutes before expiry' "$tree"
        grep -Fq 'Next attempt' "$tree"
        forbid 'Claude, ' "$tree"
        shot expiring-resets-on settings

        launch_fixture --scenario t3-banked-resets --appearance "$look" --pane expiringResets
        "$qa" ax press 'Use resets before they expire' --window settings
        tree="$out/expiring-resets-few-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        local_disclosure=$(awk '/AXDisclosureTriangle expiringResets.inventory./ { print $2; exit }' "$tree")
        "$qa" ax press "$local_disclosure" --window settings
        sleep 0.4
        "$qa" ax tree --window settings > "$tree"
        grep -Fq '100 (T3 Code)' "$tree"
        grep -Fq 'Next attempt' "$tree"
        [[ $(grep -c 'AXStaticText .*Expires in [0-9]' "$tree") == 4 ]]
        shot expiring-resets-few settings
        "$qa" ax press "$local_disclosure" --window settings
        "$qa" ax tree --window settings > "$out/expiring-resets-few-collapsed-$look.ax.txt"
        forbid 'Next attempt' "$out/expiring-resets-few-collapsed-$look.ax.txt"

        launch_fixture --scenario expiring-resets-many --appearance "$look" --pane expiringResets
        "$qa" ax press 'Use resets before they expire' --window settings
        "$qa" ax press expiringResets.inventory.primary --window settings
        sleep 0.4
        tree="$out/expiring-resets-many-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        grep -Fq '14 banked resets' "$tree"
        [[ $(grep -c 'AXStaticText .*Expires in [0-9]' "$tree") == 14 ]]
        shot expiring-resets-many settings

        launch_fixture --scenario expiring-resets-mixed --appearance "$look" --pane expiringResets
        "$qa" ax press expiringResets.inventory.research --window settings
        "$qa" ax press 'Recent outcomes (3)' --window settings
        sleep 0.4
        tree="$out/expiring-resets-mixed-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        for status in 'In progress' 'Failed, retrying' 'Next. Scheduled' 'Failed' 'Used 1 hour ago' \
            'Expired 1 day ago' '5 minutes before expiry' 'Stale reading' 'Reset inventory unavailable'; do
            grep -Fq "$status" "$tree"
        done
        grep -E 'Expires in 2 hours.*Scheduled' "$tree"
        grep -E 'Failed 1 minute ago.*No Codex limit can be reset' "$tree"
        shot expiring-resets-mixed settings

        for neighbour in warmUp accounts; do
            launch_fixture --scenario banked-resets --appearance "$look" --pane "$neighbour"
            shot "expiring-resets-neighbour-$neighbour" settings
        done

        launch_fixture --scenario copilot-no-reading --appearance "$look" --pane expiringResets
        tree="$out/expiring-resets-no-codex-$look.ax.txt"
        "$qa" ax tree --window settings > "$tree"
        grep -Fq 'No Codex accounts for expiring resets.' "$tree"
        grep -Fq 'Open Accounts' "$tree"
        forbid 'Use resets before they expire' "$tree"
        shot expiring-resets-no-codex settings
        "$qa" ax press expiringResets.openAccounts --window settings
        sleep 0.4
        "$qa" ax tree --window settings | grep -F 'accounts.'
        continue
    fi
    if [[ "$mode" == --always-open ]]; then
        always_open
        continue
    fi
    if [[ "$mode" == --use-reset ]]; then
        launch_fixture --scenario banked-resets --appearance "$look" --popover --use-reset
        "$qa" ax tree --window popover > "$out/reset-chip-$look.ax.txt"
        grep -F 'AXButton ledger.bankedResets' "$out/reset-chip-$look.ax.txt" | grep -Fq 'Use a reset, 4 left'
        shot reset-chip popover
        "$qa" ax press ledger.bankedResets --window popover
        sleep 0.5
        "$qa" ax tree --window popover > "$out/reset-confirmation-$look.ax.txt"
        grep -Fq 'Use a reset?' "$out/reset-confirmation-$look.ax.txt"
        grep -Fq 'Refill eligible limits with one banked reset.' "$out/reset-confirmation-$look.ax.txt"
        grep -F 'ledger.resetConfirm ' "$out/reset-confirmation-$look.ax.txt" | grep -Fq 'Use Reset'
        capture_window "$out/reset-confirmation-$look.png" reset-confirmation
        printf '<figure><img src="reset-confirmation-%s.png" alt="Use a reset confirmation"><figcaption>Confirmation (%s)</figcaption></figure>\n' \
            "$look" "$look" >> "$out/index.html"
        "$qa" ax press ledger.resetCancel --window popover
        "$qa" ax tree --window popover > "$out/reset-cancelled-$look.ax.txt"
        forbid 'Use a reset?' "$out/reset-cancelled-$look.ax.txt"
        "$qa" ax press ledger.bankedResets --window popover
        sleep 0.5
        "$qa" ax press ledger.resetConfirm --window popover
        "$qa" ax tree --window popover > "$out/reset-in-progress-$look.ax.txt"
        grep -F 'ledger.bankedResets' "$out/reset-in-progress-$look.ax.txt" | grep -Fq 'Using a reset…'
        shot reset-in-progress popover
        sleep 4
        "$qa" ax tree --window popover > "$out/reset-error-$look.ax.txt"
        grep -F 'ledger.resetError' "$out/reset-error-$look.ax.txt" | grep -Fq 'Couldn’t use the reset. Try again.'
        shot reset-error popover
        python3 - "$out/reset-chip-$look.check.json" "$out/reset-in-progress-$look.check.json" "$out/reset-error-$look.check.json" <<'PY'
import json
import sys

def chips(path):
    with open(path) as report:
        elements = json.load(report)["geometry"]
    pace = next(item["x"] for item in elements if item["title"] == "Pace")
    chips = sorted((item for item in elements if item["id"] == "ledger.bankedResets"), key=lambda item: item["y"])
    for chip in chips:
        gap = pace - (chip["x"] + chip["w"])
        assert abs(gap - 12) <= 0.5, f"Expected 12 pt before the pace column, got {gap}"
    return chips

idle, loading, failed = map(chips, sys.argv[1:])
assert len(idle) == len(loading) == len(failed) == 3, "Expected three Codex chip rows"
assert [item["enabled"] for item in loading] == [False, True, True], "Disable only the in-flight chip"
for before, during, after in zip(idle, loading, failed):
    assert before["enabled"] and after["enabled"], "Expected an actionable chip"
    assert all(before[key] == during[key] == after[key] for key in ("x", "w", "h")), "Reset chip column changed"
    assert before["y"] == during["y"], "The spinner moved the chip"
PY
        for source in t3 folder; do
            case "$source" in
                t3) account='100 (T3 Code)' ;;
                folder) account='billing-team@example.com (CLI folder)' ;;
            esac
            launch_fixture --scenario "$source-banked-resets" --appearance "$look" --popover --use-reset
            "$qa" ax tree --window popover > "$out/$source-reset-chip-$look.ax.txt"
            grep -F 'AXButton ledger.bankedResets' "$out/$source-reset-chip-$look.ax.txt" | grep -Fq 'Use a reset, 4 left'
            shot "$source-reset-chip" popover
            "$qa" ax press ledger.bankedResets --window popover
            sleep 0.5
            confirmation="$out/$source-reset-confirmation-$look"
            message="Refill eligible limits for $account with one banked reset."
            "$qa" ax tree --window popover > "$confirmation.ax.txt"
            grep -Fq "$message" "$confirmation.ax.txt"
            grep -F 'ledger.resetConfirm ' "$confirmation.ax.txt" | grep -Fq 'Use Reset'
            capture_window "$confirmation.png" reset-confirmation
            printf '<figure><img src="%s" alt="Attached Codex reset confirmation"><figcaption>%s confirmation (%s)</figcaption></figure>\n' \
                "${confirmation##*/}.png" "$account" "$look" >> "$out/index.html"
            if [[ "$source" == folder ]]; then
                "$qa" check --window reset-confirmation > "$confirmation.check.json"
                python3 - "$confirmation.check.json" "$message" <<'PY'
import json
import sys

with open(sys.argv[1]) as report:
    geometry = json.load(report)["geometry"]

dialog = next(item for item in geometry if item["id"] == "ledger.resetConfirmation")
title = next(item for item in geometry if item["title"] == "Use a reset?")
message = next(item for item in geometry if item["title"] == sys.argv[2])
assert message["h"] > title["h"], "Expected the long confirmation to wrap"
buttons = [next(item for item in geometry if item["id"] == key)
           for key in ("ledger.resetCancel", "ledger.resetConfirm")]
assert all(button["enabled"] for button in buttons), "Expected both confirmation buttons to be enabled"
for item in [title, message, *buttons]:
    for origin, extent in [("x", "w"), ("y", "h")]:
        assert dialog[origin] <= item[origin], f"{item['title']} starts outside the confirmation"
        assert item[origin] + item[extent] <= dialog[origin] + dialog[extent], f"{item['title']} ends outside the confirmation"
PY
            fi
            "$qa" ax press ledger.resetCancel --window popover
            "$qa" ax tree --window popover > "$out/$source-reset-cancelled-$look.ax.txt"
            forbid 'Use a reset?' "$out/$source-reset-cancelled-$look.ax.txt"
        done
        continue
    fi
    if [[ "$mode" == --banked-connected ]]; then
        for scene in banked-connected banked-resets banked-names banked-columns; do
            launch_fixture --scenario "$scene" --appearance "$look" --popover
            shot "footer-$scene" popover
        done
        launch_fixture --scenario remembered --appearance "$look" --popover
        shot footer-banked-remembered popover
        continue
    fi
    if [[ "$mode" == --logo-sidebar ]]; then
        launch_fixture --scenario multi-20 --appearance "$look" --pane menuBar
        shot menuBar-top settings
        continue
    fi
    if [[ "$mode" == --popover-footer ]]; then
        popover_footer
        continue
    fi
    if [[ "$mode" == --notifications-master ]]; then
        notifications_master
        continue
    fi
    if [[ "$mode" == --pace-notifications ]]; then
        pace_notifications
        continue
    fi
    if [[ "$mode" == --menu-bar-overflow ]]; then
        menu_bar_overflow
        continue
    fi
    if [[ "$mode" == --pace-tolerance ]]; then
        pace_sides
        pace_tolerance
        rolling_meter
        continue
    fi
    if [[ "$mode" == --pace-colors ]]; then
        pace_colors
        continue
    fi
    if [[ "$mode" == --pace-states ]]; then
        pace_states
        continue
    fi
    for layout in columns scroll; do
        launch_fixture --scenario multi-20 --appearance "$look" --popover --long-lists "$layout"
        if [[ "$look-$layout" == light-columns ]]; then
            if ! "$qa" ax tree --window popover > "$out/popover-tree.txt" 2>"$out/ax-status.txt"; then
                cat "$out/ax-status.txt" >&2
                grep -q 'Accessibility permission required' "$out/ax-status.txt" || exit 1
                can_ax=0
                echo '<p>Accessibility permission required. Scrolled captures skipped.</p>' >> "$out/index.html"
            fi
        fi
        shot "multi-20-$layout" popover
        if [[ "$layout" == scroll ]]; then bottom popover.cards multi-20-scroll popover; fi
    done
    for scene in banked-resets single-account ledger-groups; do
        launch_fixture --scenario "$scene" --appearance "$look" --popover
        shot "$scene" popover
    done
    ledger_popovers
    for pane in general appearance menuBar notifications warmUp expiringResets accounts apiSpend about; do
        launch_fixture --scenario multi-20 --appearance "$look" --pane "$pane"
        if [[ $can_ax == 1 ]]; then
            "$qa" ax select-pane "$pane" --window settings
            sleep 0.3
        fi
        shot "$pane-top" settings
        bottom settings.scroll "$pane" settings
    done
    for labels in empty one off numbers; do
        launch_fixture --scenario menubar --appearance "$look" --pane menuBar --labels "$labels"
        shot "menuBar-labels-$labels" settings
    done
    if [[ $can_ax == 1 ]]; then
        launch_fixture --scenario menubar --appearance "$look" --pane general --key
        shot "sidebar-key" settings
        launch_fixture --scenario menubar --appearance "$look" --pane notifications
        shot "notifications-enabled" settings
        "$qa" ax press "Remind me before unused usage resets" --window settings
        sleep 2
        shot "notifications-disabled" settings
        warm_up
        unavailable_settings
    fi
    if [[ $look == dark ]]; then
        launch_fixture --scenario multi-20 --appearance dark --pane apiSpend --midgrey
        shot "apiSpend-midgrey" settings
    fi
done
if [[ $can_ax != 1 || $can_shoot != 1 || $checks_pass != 1 ]]; then
    echo "The capture matrix has missing evidence or failed measurements." >&2
    exit 2
fi
if [[ "$mode" == --callouts ]]; then
    echo "Callout placement, spoken copy, example playback and accessibility actions passed"
else
    python3 Scripts/qa/validate-run.py "$out"
fi
