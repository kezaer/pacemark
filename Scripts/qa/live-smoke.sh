#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
if [[ ${1:-} != --locked ]]; then
    exec python3 -I Scripts/qa/live-smoke.py --lock-run "$PWD/Scripts/qa/live-smoke.sh" "$@"
fi
[[ -e /dev/fd/9 ]] || exit 64
shift
if [[ $# != 0 && ( $# != 3 || $1 != --product ) ]]; then
    echo "Usage: Scripts/qa/live-smoke.sh [--product UNSIGNED_BUNDLE BUILD]" >&2
    exit 64
fi
[[ -z $(git status --porcelain --untracked-files=normal) ]] || {
    echo "Live smoke requires a clean checkout to attest to its commit." >&2
    exit 1
}
sha=$(git rev-parse HEAD)
out="$PWD/.build/live-smoke/$sha"
stage='/Applications/Pacemark Live Smoke.app'

register='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
run_dir=''
staging=''
stage_owned=0
child=''
signal_jobs=''
is_smoke_bundle() {
    [[ -d "$stage" && ! -L "$stage" &&
       $(plutil -extract CFBundleIdentifier raw "$stage/Contents/Info.plist" 2>/dev/null) == org.pacemark.qa.live-smoke ]]
}
cleanup() {
    local status=$? job attempt
    trap '' INT TERM HUP QUIT
    for job in ${signal_jobs:-$child}; do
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
    signal_jobs=$child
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
if [[ $# == 0 ]]; then
    source_bundle="$PWD/.build/live-smoke/Pacemark Live Smoke.app"
    echo "Building the isolated live smoke bundle for $sha (log: $attempt_dir/build.log)"
    set -m
    Scripts/build-app.sh live-smoke 9<&- > "$attempt_dir/build.log" 2>&1 &
    child=$!
    set +m
    if ! wait "$child"; then
        tail -40 "$attempt_dir/build.log" >&2
        exit 1
    fi
else
    source_bundle=$2
    expected_build=$3
    echo "Waiting for the packaging build of $sha"
    # release-cut owns the packaging deadline and cancels this worker on failure.
    while [[ ! -d "$source_bundle" ]]; do sleep 1; done
    plist="$source_bundle/Contents/Info.plist"
    if [[ $(plutil -extract CFBundleVersion raw "$plist") != "$expected_build" ||
          $(plutil -extract PacemarkSourceRevision raw "$plist" 2>/dev/null) != "$sha" ]]; then
        echo "Live smoke bundle does not match commit $sha and build $expected_build: $source_bundle" >&2
        exit 1
    fi
fi

# Rename the complete bundle on the same volume. A crash during ditto can't leave
# an incomplete bundle at the public staging path that we can't identify on retry.
staging=$(mktemp -d /Applications/.pacemark-live-smoke.XXXXXX)
ditto "$source_bundle" "$staging/Pacemark Live Smoke.app" 9<&-
if [[ $# != 0 ]]; then
    demo="$staging/Pacemark Live Smoke.app"
    plist="$demo/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string org.pacemark.qa.live-smoke "$plist"
    plutil -replace CFBundleDisplayName -string "Pacemark Live Smoke" "$plist"
    plutil -replace CFBundleName -string "Pacemark Live Smoke" "$plist"
    codesign --force --deep --sign - "$demo" 9<&-
fi
stage_owned=1
python3 -I -c 'import os, sys; os.rename(*sys.argv[1:])' "$staging/Pacemark Live Smoke.app" "$stage"
"$register" -f "$stage" 9<&-
set -m
python3 -I Scripts/qa/live-smoke.py "$stage" "$run_dir" "$attempt_dir" "$sha" 9<&- &
child=$!
set +m
wait "$child"
