#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
if [[ $# == 1 && $1 == --skip-menu-bar ]]; then
    # Recorded in the report as the reason the status-item click step didn't run.
    export PACEMARK_LIVE_SMOKE_SKIP_MENU_BAR='Skipped with --skip-menu-bar.'
    set --
fi
if [[ $# == 0 ]]; then
    exec python3 -I Scripts/qa/live-smoke.py --lock-run "$PWD/Scripts/qa/live-smoke.sh"
fi
[[ $# == 1 && $1 == --locked && -e /dev/fd/9 ]] || {
    echo "Usage: Scripts/qa/live-smoke.sh [--skip-menu-bar]" >&2
    exit 64
}
[[ -z $(git status --porcelain --untracked-files=normal) ]] || {
    echo "Live smoke requires a clean checkout to attest to its commit." >&2
    exit 1
}
sha=$(git rev-parse HEAD)
out="$PWD/.build/live-smoke/$sha"
stage='/Applications/Pacemark Live Smoke.app'
source_bundle="$PWD/.build/live-smoke/Pacemark Live Smoke.app"
register='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
run_dir=''
staging=''
stage_owned=0
child=''
signal_jobs=''
# Bash assigns each background job its own process group with job control enabled.
set -m
is_smoke_bundle() {
    [[ -d "$stage" && ! -L "$stage" &&
       $(plutil -extract CFBundleIdentifier raw "$stage/Contents/Info.plist" 2>/dev/null) == org.pacemark.qa.live-smoke ]]
}
cleanup() {
    local status=$? job attempt
    trap '' INT TERM HUP QUIT
    for job in ${signal_jobs:-$(jobs -p)}; do
        kill -TERM -- "-$job" 2>/dev/null || true
        for ((attempt=0; attempt<30; attempt++)); do
            kill -0 -- "-$job" 2>/dev/null || break
            sleep 0.1
        done
        kill -KILL -- "-$job" 2>/dev/null || true
        wait "$job" 2>/dev/null || true
    done
    if [[ -n "$run_dir" ]]; then rm -rf "$run_dir"; fi
    if [[ "$stage_owned" == 1 ]] && is_smoke_bundle; then
        "$register" -u "$stage" >/dev/null 2>&1 || true
        rm -rf "$stage"
    fi
    if [[ -n "$staging" ]]; then rm -rf "$staging"; fi
    exit "$status"
}
interrupted() {
    local name=$1 status=$2 job
    signal_jobs=$(jobs -p)
    for job in $signal_jobs; do kill "-$name" -- "-$job" 2>/dev/null || true; done
    exit "$status"
}
trap cleanup EXIT
trap 'interrupted INT 130' INT
trap 'interrupted TERM 143' TERM
trap 'interrupted HUP 129' HUP
trap 'interrupted QUIT 131' QUIT

if [[ $(stat -f '%Su' /dev/console) != "$(id -un)" ]]; then
    echo "Live smoke needs the logged-in macOS console session." >&2
    exit 1
fi
if [[ -e "$stage" || -L "$stage" ]]; then
    if ! is_smoke_bundle; then
        echo "Unexpected bundle at the live smoke staging path. It was left in place." >&2
        exit 1
    fi
    if pgrep -f '^/Applications/Pacemark Live Smoke[.]app/Contents/MacOS/Pacemark( |$)' >/dev/null; then
        echo "A live smoke demo is still running." >&2
        exit 1
    fi
    "$register" -u "$stage" >/dev/null 2>&1 || true
    rm -rf "$stage"
fi

mkdir -p "$out"
rm -f "$out/report.json"
attempt_dir=$(mktemp -d "$out/run.XXXXXX")
run_dir=$(mktemp -d "${TMPDIR:-/tmp}/pacemark-live-smoke.XXXXXX")
command -v magick >/dev/null || { echo "Live smoke requires ImageMagick." >&2; exit 69; }
echo "Building the isolated live smoke bundle for $sha"
Scripts/build-app.sh live-smoke 9<&- > "$attempt_dir/build.log" 2>&1 &
child=$!
if ! wait "$child"; then
    tail -40 "$attempt_dir/build.log" >&2
    exit 1
fi

# Rename the complete bundle on the same volume. A crash during ditto can't leave
# an incomplete bundle at the public staging path that we can't identify on retry.
staging=$(mktemp -d /Applications/.pacemark-live-smoke.XXXXXX)
ditto "$source_bundle" "$staging/Pacemark Live Smoke.app" 9<&- &
child=$!
wait "$child"
stage_owned=1
python3 -I -c 'import os, sys; os.rename(*sys.argv[1:])' "$staging/Pacemark Live Smoke.app" "$stage"
"$register" -f "$stage" 9<&- &
child=$!
wait "$child"
python3 -I Scripts/qa/live-smoke.py "$stage" "$run_dir" "$attempt_dir" "$sha" 9<&- &
child=$!
wait "$child"
