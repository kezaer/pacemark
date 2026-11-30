#!/bin/bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch"
preferences="$HOME/Library/Preferences"
mkdir -p "$preferences"
cd "$preferences"

uuid=12345678-9abc-4abc-8abc-0123456789ab
fixtures=(
    "org.pacemark.tests.pace-tolerance.$uuid.plist"
    "org.pacemark.update-test.$uuid.plist"
    "org.pacemark.tests.probeFailures.$uuid.plist"
    "org.pacemark.tests.pace-number-probe.$uuid.plist"
    "org.pacemark.diagnostics.p6.fixture.12345.plist"
    "pacemark.review.readonly.$uuid.plist"
    "org.pacemark.qa.${uuid//-/}.plist"
    "org.pacemark.tests.pace-tolerance.plist"
    "org.pacemark.tests.update.plist"
    "org.pacemark.tests.host.plist"
)
preserved=(
    com.kezaer.pacemark.plist
    Pacemark.plist
    com.kylezantos.headroom.plist
    org.pacemark.tests.release.plist
    org.pacemark.diagnostics.p6.fixture.release.plist
)
touch "${fixtures[@]}" "${preserved[@]}"
ln -s Pacemark.plist "org.pacemark.tests.symlink.$uuid.plist"

clean="$scripts/clean-test-preferences.sh"
[[ $("$clean" --count) == "Matched ${#fixtures[@]} files" ]]
"$clean" --delete > "$scratch/deleted"
for file in "${fixtures[@]}"; do [[ ! -e "$file" ]]; done
for file in "${preserved[@]}"; do [[ -f "$file" ]]; done
[[ -L "org.pacemark.tests.symlink.$uuid.plist" ]]
[[ $("$clean" --count) == 'Matched 0 files' ]]
echo 'Preference matcher passed.'

guard="$scripts/check-test-preferences.sh"
status=0
"$guard" sh -c 'exit 23' > "$scratch/guard" || status=$?
[[ $status == 23 ]]
status=0
"$guard" touch org.pacemark.unknown-fixture.plist pacemark.unknown-fixture.plist 'Pacemark Unknown Fixture.plist' \
    > "$scratch/guard" 2>&1 || status=$?
[[ $status == 1 ]]
grep -Eq '^Preference files before [0-9]+, after [0-9]+, new 3$' "$scratch/guard"
grep -Fxq '  + org.pacemark.unknown-fixture.plist' "$scratch/guard"
grep -Fxq '  + pacemark.unknown-fixture.plist' "$scratch/guard"
grep -Fxq '  + Pacemark Unknown Fixture.plist' "$scratch/guard"
echo 'Preference guard passed.'

expect_guard_status() {
    local expected="$1" status=0
    shift
    "$@" > "$scratch/guard" 2>&1 || status=$?
    if [[ $status != "$expected" ]]; then
        cat "$scratch/guard" >&2
        return 1
    fi
}

export HOME="$scratch/attribution-home"
preferences="$HOME/Library/Preferences"
mkdir -p "$preferences"
legacy="org.pacemark.tests.pace-tolerance.$uuid.plist"
expect_guard_status 0 env CI=false "$guard" --scope swift touch "$preferences/$legacy"
grep -Fxq "  + $legacy" "$scratch/guard" || { cat "$scratch/guard" >&2; exit 1; }
grep -Fxq 'Attributed to swift: 0 new preference files and 0 new QA display profiles' "$scratch/guard"

expect_guard_status 1 env CI=false "$guard" --scope swift touch "$preferences/org.pacemark.tests.pace-tolerance.plist"
expect_guard_status 1 env CI=false "$guard" --scope mac touch "$preferences/org.pacemark.tests.update.plist"
expect_guard_status 1 env CI=false "$guard" --scope qa touch "$preferences/org.pacemark.qa.fixture.plist"
expect_guard_status 1 env CI=true "$guard" --scope mac touch "$preferences/pacemark.concurrent-legacy.plist"
echo 'Local attribution and global CI enforcement passed.'
