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
quit_requested="$scratch/quit"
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

make_plist() {
    local plist="$1/Contents/Info.plist"
    mkdir -p "$(dirname "$plist")"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleIdentifier -string "$bundle_id" "$plist"
    plutil -insert CFBundlePackageType -string APPL "$plist"
    plutil -insert CFBundleExecutable -string Pacemark "$plist"
    plutil -insert CFBundleShortVersionString -string 1.5.8 "$plist"
    plutil -insert CFBundleVersion -string "$2" "$plist"
    if [[ $# == 3 ]]; then plutil -insert PacemarkBuildDescription -string "$3" "$plist"; fi
}

make_bundle() {
    make_plist "$@"
    mkdir -p "$1/Contents/MacOS"
    cp "$scratch/executable" "$1/Contents/MacOS/Pacemark"
    codesign --sign - "$1"
}

printf '%s\n' 'int main(void) { return 0; }' | cc -x c -o "$scratch/executable" -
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
    local deadline
    touch "$quit_requested"
    if [[ -n $(sparkle_helper_pids "$bundle_id" "$cache") || -e "$cache/Installation" ]]; then
        echo "Sparkle was still staging an update when Pacemark quit." >&2
        return 1
    fi
    "$autoupdate" "$bundle_id" "$scratch" fixture </dev/null >/dev/null 2>&1 &
    # The second pass must catch a new helper and cache entry created during quit.
    mkdir -p "$cache/Installation/late"
    deadline=$((SECONDS + 30))
    while ((SECONDS < deadline)); do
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
deadline=$((SECONDS + 30))
while ((SECONDS < deadline)); do
    pids=$(sparkle_helper_pids "$bundle_id" "$cache")
    if grep -Fxq "$installer" <<< "$pids" && grep -Fxq "$progress" <<< "$pids"; then break; fi
    sleep 0.05
done
grep -Fxq "$installer" <<< "$pids"
grep -Fxq "$progress" <<< "$pids"

reject_bundle() {
    local status
    set +e
    install_pacemark "$1" "$target" "$backups" "$caches" "$bundle_id" > "$scratch/rejected" 2>&1
    status=$?
    set -e
    [[ "$status" == 1 ]]
    grep -F "$2" "$scratch/rejected"
    [[ $(bundle_version "$target") == '1.5.8 (18)' ]]
    [[ -d "$cache/Installation/staged" && -f "$services/$bundle_id-sparkle-updater" ]]
    [[ ! -e "$quit_requested" && ! -e "$registered" && ! -e "$reopened" && ! -e "$backups" ]]
    kill -0 "$installer" "$progress"
}

make_plist "$scratch/Incomplete.app" 1 '1.5.8-dev (fixture)'
reject_bundle "$scratch/Incomplete.app" 'The build has no executable.'
ditto "$source_app" "$scratch/Tampered.app"
plutil -replace CFBundleVersion -string 2 "$scratch/Tampered.app/Contents/Info.plist"
reject_bundle "$scratch/Tampered.app" "The build's code signature failed verification."

install_pacemark "$source_app" "$target" "$backups" "$caches" "$bundle_id"
[[ $(bundle_version "$target") == '1.5.8 (1) [1.5.8-dev (fixture)]' ]]
saved_apps=("$backups"/*/Pacemark.app)
[[ ${#saved_apps[@]} == 1 && $(bundle_version "${saved_apps[0]}") == '1.5.8 (18)' ]]
codesign --verify --deep --strict "${saved_apps[0]}"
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

make_bundle "$scratch/Interrupted.app" 2 '1.5.8-dev (interrupted)'
(
    mv() {
        # Interrupt the installer just after the exchange and before the backup move.
        /usr/bin/python3 -c 'import os, signal; os.kill(os.getppid(), signal.SIGTERM)'
        exit 99
    }
    set +e
    install_pacemark "$scratch/Interrupted.app" "$target" "$backups" "$caches" "$bundle_id" \
        > "$scratch/interrupted" 2>&1
    [[ $? == 143 ]]
)
[[ $(bundle_version "$target") == '1.5.8 (2) [1.5.8-dev (interrupted)]' ]]
codesign --verify --deep --strict "$target"
retained_apps=("${target%/*}"/.pacemark-install.*/Pacemark.app)
[[ ${#retained_apps[@]} == 1 && $(bundle_version "${retained_apps[0]}") == '1.5.8 (1) [1.5.8-dev (fixture)]' ]]
codesign --verify --deep --strict "${retained_apps[0]}"
grep -Fx "Pacemark bundle retained at ${retained_apps[0]}" "$scratch/interrupted"
[[ ! -e "$registered" && ! -e "$reopened" ]]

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
