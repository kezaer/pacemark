#!/bin/bash
# Inventory both locations without removing any preferences or profiles.
set -euo pipefail
allow_qa_profile=0
if [[ ${1:-} == --allow-qa-profile ]]; then
    allow_qa_profile=1
    shift
fi
[[ $# -gt 0 ]] || {
    echo 'Usage: check-test-preferences.sh [--allow-qa-profile] command [args...]' >&2
    exit 2
}

clean="$(dirname "$0")/clean-test-preferences.sh"
preferences="$HOME/Library/Preferences"
profiles=/Library/ColorSync/Profiles/Displays
fixed_profile='Pacemark QA Fixture-*.icc'
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export LC_ALL=C

snapshot_preferences() {
    if [[ -d "$preferences" ]]; then
        find "$preferences" -maxdepth 1 -type f \
            \( -name 'org.pacemark.*.plist' -o -name 'pacemark.*.plist' -o -name 'Pacemark*.plist' \) \
            -exec basename -a {} +
        "$clean" | sed '$d'
    fi
}

snapshot_profiles() {
    if [[ -d "$profiles" ]]; then
        find "$profiles" -maxdepth 1 -type f -name 'Pacemark QA*' -exec basename -a {} +
    fi
}

snapshot() {
    snapshot_preferences | sort -u > "$scratch/preferences.$1"
    snapshot_profiles | sort -u > "$scratch/profiles.$1"
}

count() { awk 'END {print NR}' "$1"; }
count_fixed_profiles() {
    awk '/^Pacemark QA Fixture-.*[.]icc$/ {n++} END {print n+0}' "$1"
}
report() {
    local label="$1" kind="$2"
    comm -13 "$scratch/$kind.before" "$scratch/$kind.after" > "$scratch/$kind.new"
    echo "$label before $(count "$scratch/$kind.before"), after $(count "$scratch/$kind.after"), new $(count "$scratch/$kind.new")"
    sed 's/^/  + /' "$scratch/$kind.new"
}

snapshot before
status=0
"$@" || status=$?
# cfprefsd and ColorSync can flush after the child process exits.
sleep 1
snapshot after
report "Preference files" preferences
report "QA display profiles" profiles

if [[ -s "$scratch/preferences.new" ]]; then
    echo 'Test or QA command left new preference files.' >&2
    exit 1
fi

if [[ "$allow_qa_profile" == 1 ]]; then
    # The display name distinguishes this one-time ColorSync registration from
    # historical profiles. The suffix is the display UUID assigned by macOS.
    fixed_before=$(count_fixed_profiles "$scratch/profiles.before")
    fixed_after=$(count_fixed_profiles "$scratch/profiles.after")
    if [[ "$fixed_after" -gt 1 ]]; then
        echo 'QA has more than one profile for its fixed display.' >&2
        exit 1
    fi
    if [[ "$fixed_before" == 0 && $(count "$scratch/profiles.new") == 1 &&
          $(cat "$scratch/profiles.new") == $fixed_profile ]]; then
        echo 'Allowed first registration of the fixed QA display profile.'
        exit "$status"
    fi
fi

if [[ -s "$scratch/profiles.new" ]]; then
    echo 'Test or QA command left new display profiles.' >&2
    exit 1
fi
exit "$status"
