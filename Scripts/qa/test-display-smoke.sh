#!/bin/bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts/qa"
cp "$scripts/qa/display-smoke.sh" "$fixture/Scripts/qa/"
cp "$scripts/clean-test-preferences.sh" "$fixture/Scripts/"
touch "$fixture/Scripts/check-test-preferences.sh"
chmod +x "$fixture/Scripts/check-test-preferences.sh"
printf '#!/bin/sh\ntouch "$LEDGER_RHYTHM_RAN"\n' > "$fixture/Scripts/qa/ledger-rhythm.sh"
chmod +x "$fixture/Scripts/qa/ledger-rhythm.sh"

export HOME="$fixture/home"
cat > "$fixture/Scripts/qa/pacemark-qa" <<'SH'
#!/bin/bash
set -euo pipefail
if [[ $1 == run ]]; then
    shift 2
    exec "$@"
fi
[[ $* == 'display probe' ]]
[[ "$SMOKE_CASE" != skip ]] || exit 77
if [[ ! -e "$FAKE_PROFILES/connected" ]]; then
    touch "$FAKE_PROFILES/connected"
    touch "$FAKE_PROFILES/Pacemark QA Fixture-12345678-9abc-4abc-8abc-0123456789ab.icc"
    if [[ "$SMOKE_CASE" == fallback || "$SMOKE_CASE" == duplicate ]]; then
        touch "$FAKE_PROFILES/Pacemark QA Fixture Fallback-12345678-9abc-4abc-8abc-0123456789ab.icc"
    fi
    if [[ "$SMOKE_CASE" == duplicate ]]; then
        touch "$FAKE_PROFILES/Pacemark QA Fixture Fallback-12345678-9abc-4abc-8abc-FFFFFFFFFFFF.icc"
    fi
    if [[ "$SMOKE_CASE" == leak ]]; then
        touch "$FAKE_PROFILES/Pacemark QA-12345678-9abc-4abc-8abc-0123456789ab.icc"
    fi
fi
echo 42
SH
chmod +x "$fixture/Scripts/qa/pacemark-qa"

for case in ledger display-only fallback duplicate leak skip; do
    export SMOKE_CASE="$case" FAKE_PROFILES="$fixture/profiles-$case"
    export LEDGER_RHYTHM_RAN="$fixture/ledger-$case-ran"
    mkdir "$FAKE_PROFILES"
    guard="$fixture/Scripts/check-test-preferences.sh"
    sed "s|^profiles=.*|profiles=\"$FAKE_PROFILES\"|" "$scripts/check-test-preferences.sh" > "$guard"
    status=0
    if [[ "$case" != ledger ]]; then
        "$fixture/Scripts/qa/display-smoke.sh" --display-only > "$fixture/log" 2>&1 || status=$?
    else
        "$fixture/Scripts/qa/display-smoke.sh" > "$fixture/log" 2>&1 || status=$?
    fi
    case "$case" in ledger|display-only|fallback) expected=0 ;; skip) expected=77 ;; *) expected=1 ;; esac
    if [[ $status != "$expected" ]]; then
        cat "$fixture/log" >&2
        echo "Display smoke $case returned $status, expected $expected" >&2
        exit 1
    fi
    if [[ $case == leak ]]; then
        grep -Fq 'Pacemark QA-12345678-9abc-4abc-8abc-0123456789ab.icc' "$fixture/log"
    fi
    if [[ $case == skip ]]; then
        grep -Fq 'SKIP:' "$fixture/log"
    fi
    if [[ $case == ledger ]]; then
        test -f "$LEDGER_RHYTHM_RAN"
    else
        test ! -e "$LEDGER_RHYTHM_RAN"
    fi
done
test ! -e "$fixture/profiles-ledger/connected"
test -f "$fixture/profiles-display-only/connected"
echo 'Display smoke tests one connection, first profile registration and unsupported hosts.'
