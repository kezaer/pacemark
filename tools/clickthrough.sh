#!/bin/bash
# R-35 click-through: press each control through Accessibility on the QA display and record
# what happened. Usage: clickthrough.sh <output-directory> (run from the checkout to test).
set -u
out=${1:?output directory}
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/.."
qa=Scripts/qa/pacemark-qa
export PACEMARK_QA_SESSION="antislop-click:$out"
log="$out/clickthrough.txt"
: > "$log"
for attempt in $(seq 1 30); do
    if "$qa" display up >/dev/null; then break; fi
    [[ $attempt -lt 30 ]] || exit 1
    sleep 5
done
trap '"$qa" display down >/dev/null 2>&1 || true' EXIT
launch() { "$qa" launch "$@" >/dev/null 2>&1 || "$qa" launch "$@" >/dev/null; }
tree() { "$qa" ax tree --window "$1" 2>&1; }
# step <label> <window> <pattern> : records PASS when the tree matches after the action.
check() {
    local label="$1" window="$2" pattern="$3" snapshot
    snapshot=$(tree "$window")
    if grep -Eq -- "$pattern" <<<"$snapshot"; then
        echo "PASS  $label -> $(grep -Em1 -- "$pattern" <<<"$snapshot" | awk '{$1=$1};1' | cut -c1-150)" >> "$log"
    else
        echo "FAIL  $label -> pattern '$pattern' not found" >> "$log"
    fi
}
press() { "$qa" ax press "$1" --window "$2" >/dev/null 2>&1 || echo "FAIL  press $1 ($2) -> AX press failed" >> "$log"; }

for look in light dark; do
    echo "## $look" >> "$log"
    # Popover footer.
    launch --scenario multi-4 --appearance "$look" --popover
    check "popover opens with account rows" popover 'Personal account'
    press popover.footer.refresh popover; sleep 0.3
    check "Refresh (⌘R button) starts a refresh" popover 'Refreshing|Checking|of [0-9]'
    sleep 3
    check "refresh settles back to a freshness line" popover 'Updated|just now'
    press popover.footer.settings popover; sleep 1
    if tree popover | grep -q 'QA window unavailable'; then
        echo "PASS  Settings glyph -> popover dismissed to open Settings" >> "$log"
    else
        echo "FAIL  Settings glyph -> popover still open" >> "$log"
    fi
    # Empty state action.
    launch --scenario empty --appearance "$look" --popover
    check "empty popover explains itself" popover 'No accounts to show|No Accounts'
    press 'Set Up Accounts…' popover; sleep 1
    if tree popover | grep -q 'QA window unavailable'; then
        echo "PASS  Set Up Accounts… -> popover dismissed to open Settings › Accounts" >> "$log"
    else
        echo "FAIL  Set Up Accounts… -> popover still open" >> "$log"
    fi
    # Sign-in rows: the Sign In button exists and is enabled (pressing it opens Terminal,
    # which this run does not do on the user's main display).
    launch --scenario sign-in --appearance "$look" --popover
    check "sign-in row offers Sign In" popover 'AXButton.*Sign In'
    # Settings: every pane is reachable from the sidebar.
    launch --scenario multi-4 --appearance "$look" --pane general --notification-status authorized
    for pane in general appearance menuBar notifications warmUp accounts apiSpend about; do
        "$qa" ax select-pane "$pane" --window settings >/dev/null 2>&1; sleep 0.4
        check "sidebar → $pane" settings "AXHeading|AXStaticText"
    done
    "$qa" ax select-pane general --window settings >/dev/null; sleep 0.4
    "$qa" ax increment general.paceGreenLimit --window settings >/dev/null
    check "General: On pace within +1" settings 'general.paceGreenLimit .*11 points'
    press general.resetPaceTolerance settings; sleep 0.3
    check "General: Reset to Default" settings 'general.paceGreenLimit .*10 points'
    press general.forgetHistory settings; sleep 0.6
    check "General: Forget History" settings 'History Forgotten'
    "$qa" ax select-pane appearance --window settings >/dev/null; sleep 0.4
    press 'What’s used' settings; sleep 0.4
    check "Popover pane: What’s used" settings 'Used'
    press 'popoverSettings.show.claude/primary.fiveHour' settings; sleep 0.3
    check "Popover pane: hide Claude 5h" settings 'popoverSettings.show.claude/primary.fiveHour .* 0$'
    "$qa" ax select-pane notifications --window settings >/dev/null; sleep 0.4
    press 'Allow notifications' settings; sleep 0.8
    check "Notifications: master switch off" settings 'AXCheckBox +Allow notifications 0$'
    press 'Allow notifications' settings; sleep 0.8
    check "Notifications: master switch on" settings 'AXCheckBox +Allow notifications 1$'
    press 'Remind me before unused usage resets' settings; sleep 1.5
    check "Notifications: reminders on" settings 'Add Reminder|reminder'
    "$qa" ax select-pane warmUp --window settings >/dev/null; sleep 0.4
    press 'Warm up idle limits' settings; sleep 2
    check "Warm-up: switch on" settings 'Warm up idle limits 1'
    "$qa" ax select-pane menuBar --window settings >/dev/null; sleep 0.4
    press 'Tightest only' settings; sleep 0.6
    check "Menu Bar: Tightest only" settings 'Tightest meter'
    "$qa" ax select-pane accounts --window settings >/dev/null; sleep 0.4
    press 'accounts.Grok' settings; sleep 0.8
    check "Accounts: Grok off" settings 'accounts.Grok .* 0$'
    press 'accounts.Grok' settings; sleep 0.8
    check "Accounts: Grok back on" settings 'accounts.Grok .* 1$'
    "$qa" ax select-pane apiSpend --window settings >/dev/null; sleep 0.4
    press 'Last 30 days' settings; sleep 0.4
    check "API Spend: Last 30 days" settings 'AXRadioButton +Last 30 days 1'
    # Menu bar status item.
    launch --scenario pace-states --appearance "$look" --status-item
    check "menu bar meters render with spoken readings" status 'AXImage'
done
echo "$(grep -c '^PASS' "$log") pass, $(grep -c '^FAIL' "$log") fail" >> "$log"
