#!/bin/bash
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/stamp-local-version.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
plist="$scratch/Info.plist"
git init -q "$scratch/source"
cd "$scratch/source"
git config user.name Fixture
git config user.email fixture@example.test
printf 'original\n' > source
git add source
git -c commit.gpgsign=false commit -qm fixture
revision=$(git rev-parse --short=7 HEAD)

stamp() {
  plutil -create xml1 "$plist"
  plutil -insert CFBundleShortVersionString -string "${1:-1.5.1}" "$plist"
  plutil -insert CFBundleVersion -string 11 "$plist"
  plutil -insert SUEnableAutomaticChecks -bool YES "$plist"
  plutil -insert SUAllowsAutomaticUpdates -bool YES "$plist"
  bash "$script" "$plist"
  [[ $(plutil -extract CFBundleShortVersionString raw "$plist") == 1.5.1 ]]
}

assert_dev() {
  stamp
  [[ $(plutil -extract PacemarkBuildDescription raw "$plist") == "1.5.1-dev ($1)" ]]
  [[ $(plutil -extract CFBundleVersion raw "$plist") == 1 ]]
  [[ $(plutil -extract SUEnableAutomaticChecks raw "$plist") == false ]]
  [[ $(plutil -extract SUAllowsAutomaticUpdates raw "$plist") == false ]]
}

git tag v1.5.0
assert_dev "$revision"

git tag -a v1.5.1 -m 'Release' --no-sign
stamp
[[ $(plutil -extract CFBundleVersion raw "$plist") == 11 ]]
[[ $(plutil -extract SUEnableAutomaticChecks raw "$plist") == true ]]
[[ $(plutil -extract SUAllowsAutomaticUpdates raw "$plist") == true ]]
if plutil -extract PacemarkBuildDescription raw "$plist" >/dev/null 2>&1; then
  echo 'A clean release tag received a development label.' >&2
  exit 1
fi

printf 'edited\n' >> source
assert_dev "$revision-dirty"
git restore source
touch untracked
assert_dev "$revision-dirty"

rm untracked
stamp 0.0.0
[[ $(plutil -extract PacemarkBuildDescription raw "$plist") == "1.5.1-dev ($revision)" ]]
[[ $(plutil -extract CFBundleVersion raw "$plist") == 1 ]]
[[ $(plutil -extract SUEnableAutomaticChecks raw "$plist") == false ]]
