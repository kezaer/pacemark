#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
[[ $# == 0 ]] || { echo "Usage: Scripts/qa/live-smoke.sh" >&2; exit 64; }
[[ -z $(git status --porcelain --untracked-files=normal) ]] || {
    echo "Live smoke requires a clean checkout to attest to its commit." >&2
    exit 1
}
sha=$(git rev-parse HEAD)
out="$PWD/.build/live-smoke/$sha"
stage='/Applications/Pacemark Live Smoke.app'
source_bundle="$PWD/.build/live-smoke/Pacemark Live Smoke.app"
register='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
mkdir -p "$out"
# The fixed staged path also serializes concurrent runs from other checkouts.
if ! mkdir "$stage"; then
    echo "The live smoke staging path is already in use or /Applications is not writable." >&2
    exit 1
fi
run_dir=''
cleanup() {
    local status=$?
    if [[ -n "$run_dir" ]]; then rm -rf "$run_dir"; fi
    "$register" -u "$stage" >/dev/null 2>&1 || true
    rm -rf "$stage"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
rm -f "$out/report.json"
attempt=$(mktemp -d "$out/run.XXXXXX")
run_dir=$(mktemp -d "${TMPDIR:-/tmp}/pacemark-live-smoke.XXXXXX")
if [[ $(stat -f '%Su' /dev/console) != "$(id -un)" ]]; then
    echo "Live smoke needs the logged-in macOS console session." >&2
    exit 1
fi
command -v magick >/dev/null || { echo "Live smoke requires ImageMagick." >&2; exit 69; }
echo "Building the isolated live smoke bundle for $sha"
if ! Scripts/build-app.sh live-smoke > "$attempt/build.log" 2>&1; then
    tail -40 "$attempt/build.log" >&2
    exit 1
fi
ditto "$source_bundle" "$stage"
"$register" -f "$stage"
python3 Scripts/qa/live-smoke.py "$stage" "$run_dir" "$attempt" "$sha"
