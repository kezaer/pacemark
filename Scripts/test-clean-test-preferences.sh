#!/bin/bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/bin"
cat > "$scratch/bin/sleep" <<'SH'
#!/bin/sh
# The fixture writes files directly and has no deferred cfprefsd or ColorSync work.
case "$*" in
    1|11) exit 0 ;;
    *) exec /bin/sleep "$@" ;;
esac
SH
chmod +x "$scratch/bin/sleep"
export PATH="$scratch/bin:$PATH"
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
    "org.pacemark.review.${uuid//-/}.plist"
    "org.pacemark.qa.${uuid//-/}.plist"
    "org.pacemark.qa.$uuid.plist"
    "org.pacemark.tests.pace-tolerance.plist"
    "org.pacemark.tests.update.plist"
    "org.pacemark.tests.warm-up.plist"
    "org.pacemark.tests.update.run-$uuid.plist"
    "org.pacemark.tests.warm-up.run-$uuid.plist"
    "org.pacemark.tests.pace-tolerance.run-$uuid.plist"
    "org.pacemark.tests.host.plist"
)
preserved=(
    com.kezaer.pacemark.plist
    Pacemark.plist
    com.kylezantos.headroom.plist
    org.pacemark.tests.release.plist
    org.pacemark.tests.update.run-invalid.plist
    org.pacemark.diagnostics.p6.fixture.release.plist
    org.pacemark.diagnostics.release.plist
    org.pacemark.review.release.plist
)
touch "${fixtures[@]}" "${preserved[@]}"
ln -s Pacemark.plist "org.pacemark.tests.symlink.$uuid.plist"

clean="$scripts/clean-test-preferences.sh"
printf '%s\n' "${fixtures[@]}" | LC_ALL=C sort > "$scratch/expected"
"$clean" | sed '$d' | LC_ALL=C sort > "$scratch/matched"
diff -u "$scratch/expected" "$scratch/matched"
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
cat > "$scratch/bin/swift" <<'SH'
#!/bin/sh
if [ -n "${FIXTURE_PREFIX:-}" ]; then
    touch "$TEST_PREFS_DIR/$FIXTURE_PREFIX.run-$PACEMARK_TEST_PREFERENCES_RUN_ID.00abcd12.plist"
else
    touch "$LEGACY_PLIST"
fi
SH
cp "$scratch/bin/swift" "$scratch/bin/xcodebuild"
chmod +x "$scratch/bin/swift" "$scratch/bin/xcodebuild"
expect_guard_status 1 env CI=false LEGACY_PLIST="$preferences/$legacy" "$guard" swift test
grep -Fxq "  + $legacy" "$scratch/guard" || { cat "$scratch/guard" >&2; exit 1; }
expect_guard_status 1 env CI=false LEGACY_PLIST="$preferences/org.pacemark.update-test.$uuid.plist" "$scripts/test-mac-app.sh"
legacy="org.pacemark.tests.pace-tolerance.${uuid/12345678/11223344}.plist"
expect_guard_status 0 env CI=false LEGACY_PLIST="$preferences/$legacy" PACEMARK_LEAK_GUARD_ATTRIBUTE=1 "$guard" swift test
grep -Fxq 'Attributed to swift: 0 new preference files and 0 new QA display profiles' "$scratch/guard"

expect_guard_status 1 env CI=false "$guard" --attribute swift touch "$preferences/org.pacemark.tests.pace-tolerance.plist"
expect_guard_status 1 env CI=false "$guard" --attribute swift touch "$preferences/org.pacemark.tests.warm-up.plist"
expect_guard_status 1 env CI=false "$guard" --attribute mac touch "$preferences/org.pacemark.tests.update.plist"
expect_guard_status 1 env CI=false "$guard" --attribute qa touch "$preferences/org.pacemark.qa.fixture.plist"
expect_guard_status 1 env CI=true PACEMARK_SHARED_TEST_MACHINE=0 \
    "$guard" --attribute mac touch "$preferences/pacemark.concurrent-legacy.plist"
echo 'Local attribution and global CI enforcement passed.'

export TEST_PREFS_DIR="$preferences"
export OTHER_TEST_RUN_ID="$uuid"
expect_guard_status 0 env CI=false FIXTURE_PREFIX=org.pacemark.tests.update "$guard" swift test
grep -Eq '^Preference files before [0-9]+, after [0-9]+, new 0$' "$scratch/guard"
expect_guard_status 1 env CI=false FIXTURE_PREFIX=org.pacemark.tests.unregistered "$guard" swift test
grep -Fq 'org.pacemark.tests.unregistered.run-' "$scratch/guard"
export CONCURRENT_PREFS_START="$scratch/concurrent-start"
export CONCURRENT_PREFS_DONE="$scratch/concurrent-done"
(
    deadline=$((SECONDS + 30))
    while [[ ! -e "$CONCURRENT_PREFS_START" ]]; do
        ((SECONDS < deadline)) || exit 1
        sleep 0.02
    done
    touch "$preferences/org.pacemark.tests.update.run-$OTHER_TEST_RUN_ID.plist"
    touch "$CONCURRENT_PREFS_DONE"
) &
foreign_writer=$!
expect_guard_status 0 env CI=true PACEMARK_SHARED_TEST_MACHINE=1 "$guard" bash -c '
    set -eu
    [[ $PACEMARK_TEST_PREFERENCES_RUN_ID != "$OTHER_TEST_RUN_ID" ]]
    [[ $TEST_RUNNER_PACEMARK_TEST_PREFERENCES_RUN_ID == "$PACEMARK_TEST_PREFERENCES_RUN_ID" ]]
    touch "$CONCURRENT_PREFS_START"
    deadline=$((SECONDS + 30))
    while [[ ! -e "$CONCURRENT_PREFS_DONE" ]]; do
        ((SECONDS < deadline)) || exit 23
        sleep 0.02
    done
'
wait "$foreign_writer"
grep -Fxq 'Ignored 1 preference file(s) from other test runs.' "$scratch/guard"

expect_guard_status 1 env CI=false "$guard" sh -eu -c '
    touch "$TEST_PREFS_DIR/org.pacemark.tests.update.run-$PACEMARK_TEST_PREFERENCES_RUN_ID.plist"
    touch "$TEST_PREFS_DIR/org.pacemark.tests.warm-up.run-$OTHER_TEST_RUN_ID.plist"
'
grep -Fxq 'Test or QA command left new preference files.' "$scratch/guard"
grep -Fxq 'Ignored 1 preference file(s) from other test runs.' "$scratch/guard"

expect_guard_status 1 env CI=false "$guard" touch "$preferences/org.pacemark.tests.update.run-invalid.plist"
expect_guard_status 1 env CI=true PACEMARK_SHARED_TEST_MACHINE=0 "$guard" \
    touch "$preferences/org.pacemark.tests.pace-tolerance.run-$OTHER_TEST_RUN_ID.plist"
echo 'Concurrent fixture attribution and current-run leak detection passed.'
