#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/pacemark.sh

scratch=$(mktemp -d "${TMPDIR:-${HOME}/Library/Caches}/pacemark-install-test.XXXXXX")
bundle_id="org.pacemark.tests.install.$$"
source_app="$scratch/Source.app"
target="$scratch/Applications/Pacemark.app"
backups="$scratch/Backups"
caches="$scratch/Caches"
cache="$caches/$bundle_id/org.sparkle-project.Sparkle"
other_cache="$caches/$bundle_id.other/org.sparkle-project.Sparkle"
autoupdate="$scratch/Pacemark With Spaces.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
updater="$cache/Launcher/fixture/Updater.app/Contents/MacOS/Updater"
registered="$scratch/registered"
reopened="$scratch/reopened"
services="$scratch/services"
cleanup() {
    local pid
    for pid in $(jobs -pr) $(sparkle_helper_pids "$bundle_id" "$cache"); do
        kill -TERM "$pid" 2>/dev/null || true
    done
    wait
    rm -rf "$scratch"
}
trap cleanup EXIT
mkdir -p "$services"

make_bundle() {
    local plist="$1/Contents/Info.plist"
    mkdir -p "$(dirname "$plist")"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleShortVersionString -string 1.5.8 "$plist"
    plutil -insert CFBundleVersion -string "$2" "$plist"
    if [[ $# == 3 ]]; then plutil -insert PacemarkBuildDescription -string "$3" "$plist"; fi
}

make_bundle "$source_app" 1 '1.5.8-dev (fixture)'
make_bundle "$target" 18
mkdir -p "$(dirname "$autoupdate")" "$(dirname "$updater")" \
    "$cache/Installation/staged" "$cache/PersistentDownloads/staged" "$cache/Other" \
    "$other_cache/Installation/staged"
cat > "$scratch/helper.c" <<'C'
#include <signal.h>
int main(void) {
    int received;
    sigset_t signals;
    sigemptyset(&signals);
    sigaddset(&signals, SIGTERM);
    sigprocmask(SIG_BLOCK, &signals, 0);
    return sigwait(&signals, &received);
}
C
cc "$scratch/helper.c" -o "$autoupdate"
cp "$autoupdate" "$updater"

launchctl() {
    local label=${2##*/}
    case "$1" in
        print) [[ -f "$services/$label" ]] ;;
        bootout)
            # Refuse a named service without touching any real launchd jobs.
            if [[ -f "$services/refuse" ]]; then return 1; fi
            rm "$services/$label"
            printf '%s\n' "$label" >> "$scratch/stopped"
            ;;
    esac
}

quit_pacemark() {
    if [[ -n $(sparkle_helper_pids "$bundle_id" "$cache") || -e "$cache/Installation" ]]; then
        echo "Sparkle was still staging an update when Pacemark quit." >&2
        return 1
    fi
    "$autoupdate" "$bundle_id" "$scratch" fixture </dev/null >/dev/null 2>&1 &
    # The second pass must catch a new helper and cache entry created during quit.
    mkdir -p "$cache/Installation/late"
    for ((attempt=0; attempt<40; attempt++)); do
        if [[ -n $(sparkle_helper_pids "$bundle_id" "$cache") ]]; then
            echo true
            return
        fi
        sleep 0.05
    done
    echo "The late Sparkle fixture did not start." >&2
    return 1
}

register_pacemark() { printf '%s\n' "$1" > "$registered"; }
open() { printf '%s\n' "$1" > "$reopened"; }

touch "$services/$bundle_id-sparkle-updater" "$services/$bundle_id-sparkle-progress" \
    "$services/$bundle_id.other-sparkle-updater"
"$autoupdate" "$bundle_id" "$scratch" fixture & installer=$!
"$updater" "$target" 0 & progress=$!
"$autoupdate" "$bundle_id.other" "$scratch" fixture & other=$!
for ((attempt=0; attempt<40; attempt++)); do
    pids=$(sparkle_helper_pids "$bundle_id" "$cache")
    if grep -Fxq "$installer" <<< "$pids" && grep -Fxq "$progress" <<< "$pids"; then break; fi
    sleep 0.05
done
grep -Fxq "$installer" <<< "$pids"
grep -Fxq "$progress" <<< "$pids"
install_pacemark "$source_app" "$target" "$backups" "$caches" "$bundle_id"
[[ $(bundle_version "$target") == '1.5.8 (1) [1.5.8-dev (fixture)]' ]]
[[ $(cat "$registered") == "$target" && $(cat "$reopened") == "$target" ]]
[[ -z $(sparkle_helper_pids "$bundle_id" "$cache") ]]
[[ ! -e "$cache/Installation" && ! -e "$cache/PersistentDownloads" && ! -e "$cache/Launcher" ]]
[[ -d "$other_cache/Installation/staged" && -d "$cache/Other" ]]
[[ -f "$services/$bundle_id.other-sparkle-updater" ]]
[[ $(sort "$scratch/stopped") == $(printf '%s\n' "$bundle_id-sparkle-progress" "$bundle_id-sparkle-updater") ]]
kill -0 "$other"

rm "$registered" "$reopened"
touch "$services/$bundle_id-sparkle-updater" "$services/refuse"
set +e
install_pacemark "$source_app" "$target" "$backups" "$caches" "$bundle_id" > "$scratch/refused" 2>&1
status=$?
set -e
[[ "$status" == 1 ]]
grep -F 'Could not stop Sparkle job' "$scratch/refused"
[[ $(bundle_version "$target") == '1.5.8 (1) [1.5.8-dev (fixture)]' ]]
[[ ! -e "$registered" && ! -e "$reopened" ]]
rm "$services/refuse"

sleep() {
    # Simulate an external replacement during the post-install settle.
    if [[ "$1" == 1 ]]; then
        plutil -remove PacemarkBuildDescription "$target/Contents/Info.plist"
    else
        /bin/sleep "$@"
    fi
}
set +e
install_pacemark "$source_app" "$target" "$backups" "$caches" "$bundle_id" > "$scratch/replaced" 2>&1
status=$?
set -e
[[ "$status" == 1 ]]
grep -F 'Pacemark installation failed. Expected 1.5.8 (1) [1.5.8-dev (fixture)] but found 1.5.8 (1)' "$scratch/replaced"
[[ ! -e "$registered" && ! -e "$reopened" ]]
printf '%s\n' 'Pacemark install fixtures passed.'
