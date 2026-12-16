#!/bin/bash
# Inventory both locations without removing any preferences or profiles.
set -euo pipefail
allow_qa_profile=0
scope=global
usage() {
    echo 'Usage: check-test-preferences.sh [--attribute swift|mac|qa] [--allow-qa-profile] command [args...]' >&2
    exit 2
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --allow-qa-profile) allow_qa_profile=1; shift ;;
        --attribute)
            [[ $# -ge 2 ]] || usage
            scope="$2"
            case "$scope" in swift|mac|qa) ;; *) usage ;; esac
            shift 2
            ;;
        --) shift; break ;;
        *) break ;;
    esac
done
[[ $# -gt 0 ]] || usage
if [[ "$scope" == global && ${PACEMARK_LEAK_GUARD_ATTRIBUTE:-0} == 1 ]]; then
    case "${1##*/}" in
        swift) if [[ ${2:-} == test ]]; then scope=swift; fi ;;
        xcodebuild) scope=mac ;;
        ui-pass.sh) scope=qa ;;
    esac
fi
strict_inventory=0
if [[ ( ${CI:-} == true || ${CI:-} == 1 ) && ${PACEMARK_SHARED_TEST_MACHINE:-0} != 1 ]]; then
    strict_inventory=1
    scope=global
fi

# Xcode forwards TEST_RUNNER_* variables to the hosted test with the prefix removed.
# SwiftPM inherits the unprefixed variable directly.
run_id=$(uuidgen | tr '[:upper:]' '[:lower:]')
export PACEMARK_TEST_PREFERENCES_RUN_ID="$run_id"
export TEST_RUNNER_PACEMARK_TEST_PREFERENCES_RUN_ID="$run_id"
persistent_fixture='^org[.]pacemark[.]tests[.](pace-tolerance|update|warm-up)'
run_fixture="$persistent_fixture"'[.]run-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}([.][0-9a-f]{8})?[.]plist$'
legacy_fixture="$persistent_fixture"'[.]plist$'

clean="$(dirname "$0")/clean-test-preferences.sh"
preferences="$HOME/Library/Preferences"
profiles=/Library/ColorSync/Profiles/Displays
fixed_profile='^Pacemark QA Fixture( Fallback)?-.*[.]icc$'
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
    awk -v pattern="$1" '$0 ~ pattern {n++} END {print n+0}' "$2"
}
report() {
    local label="$1" kind="$2"
    comm -13 "$scratch/$kind.before" "$scratch/$kind.after" > "$scratch/$kind.new"
    echo "$label before $(count "$scratch/$kind.before"), after $(count "$scratch/$kind.after"), new $(count "$scratch/$kind.new")"
    sed 's/^/  + /' "$scratch/$kind.new"
}

run_preferences() {
    local name
    while IFS= read -r name; do
        if [[ "$name" =~ $run_fixture && "$name" != *".run-$run_id."* ]]; then
            continue
        fi
        if [[ "$scope" == global && "$name" =~ $legacy_fixture ]]; then
            # Unmigrated worktrees can still create these three fixed suites.
            continue
        fi
        printf '%s\n' "$name"
    done
}

attribute_preferences() {
    local name
    while IFS= read -r name; do
        if [[ "$name" =~ $run_fixture && "$name" == *".run-$run_id."* ]]; then
            printf '%s\n' "$name"
            continue
        fi
        case "$scope:$name" in
            *:Pacemark.plist|swift:org.pacemark.tests.pace-tolerance.plist|swift:org.pacemark.tests.warm-up.plist|swift:PacemarkPackageTests*.plist|\
            mac:org.pacemark.tests.update.plist|mac:org.pacemark.tests.host.plist|\
            qa:org.pacemark.qa.fixture.plist|qa:PacemarkQA*.plist)
                printf '%s\n' "$name"
                ;;
        esac
    done
}

snapshot before
status=0
# Keep both attempts inside the same inventory check. A leak always fails the job.
if [[ ${PACEMARK_RETRY_TESTS:-0} == 1 ]]; then
    python3 -B "$(dirname "$0")/ci_retry.py" "$@" || status=$?
else
    "$@" || status=$?
fi
# cfprefsd and ColorSync can flush after the child process exits.
sleep 1
# Persistent-defaults fixtures (Tests/PacemarkTestSupport) don't wait for cfprefsd in teardown.
# After a test run, give it one ~10 s write batch, then remove this run's fixture files.
case "${1##*/}:${2:-}" in
    swift:test|xcodebuild:*)
        sleep 11
        # Remove only declared fixture suites. The inventory must still report unexpected domains.
        if [[ -d "$preferences" ]]; then
            find "$preferences" -maxdepth 1 -type f -name "org.pacemark.tests.*.run-$run_id.*.plist" \
                -exec basename -a {} + | while IFS= read -r name; do
                if [[ "$name" =~ $run_fixture ]]; then
                    rm -f "$preferences/$name"
                fi
            done
        fi
        ;;
esac
snapshot after
report "Preference files" preferences
report "QA display profiles" profiles

new_preferences="$scratch/preferences.new"
new_profiles="$scratch/profiles.new"
if [[ "$strict_inventory" == 0 ]]; then
    run_preferences < "$new_preferences" > "$scratch/preferences.run"
    new_preferences="$scratch/preferences.run"
    ignored=$(( $(count "$scratch/preferences.new") - $(count "$new_preferences") ))
    if [[ "$ignored" -gt 0 ]]; then
        echo "Ignored $ignored preference file(s) from other test runs."
    fi
fi
if [[ "$scope" != global ]]; then
    # These are the fixed domains used by the test runners and QA fixture. Keep
    # reporting global additions so races or older checkouts are visible.
    attribute_preferences < "$new_preferences" > "$scratch/preferences.attributed"
    new_preferences="$scratch/preferences.attributed"
    new_profiles="$scratch/profiles.attributed"
    : > "$new_profiles"
    if [[ "$scope" == qa ]]; then
        awk -v pattern="$fixed_profile" '$0 ~ pattern' "$scratch/profiles.new" > "$new_profiles"
    fi
    echo "Attributed to $scope: $(count "$new_preferences") new preference files and $(count "$new_profiles") new QA display profiles"
fi

if [[ -s "$new_preferences" ]]; then
    echo 'Test or QA command left new preference files.' >&2
    exit 1
fi

if [[ "$allow_qa_profile" == 1 ]]; then
    # ColorSync may register each fixed display identity on first use.
    for name in 'Pacemark QA Fixture' 'Pacemark QA Fixture Fallback'; do
        pattern="^$name-.*[.]icc$"
        fixed_before=$(count_fixed_profiles "$pattern" "$scratch/profiles.before")
        fixed_after=$(count_fixed_profiles "$pattern" "$scratch/profiles.after")
        if [[ "$fixed_after" -gt 1 ]]; then
            echo "QA has more than one profile for $name." >&2
            exit 1
        fi
        if [[ "$fixed_before" == 0 && $(count_fixed_profiles "$pattern" "$new_profiles") == 1 ]]; then
            echo "Allowed first registration of the $name display profile."
            awk -v pattern="$pattern" '$0 !~ pattern' "$new_profiles" > "$scratch/profiles.filtered"
            mv "$scratch/profiles.filtered" "$new_profiles"
        fi
    done
fi

if [[ -s "$new_profiles" ]]; then
    echo 'Test or QA command left new display profiles.' >&2
    exit 1
fi
exit "$status"
