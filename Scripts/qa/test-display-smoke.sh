#!/bin/bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts/qa" "$fixture/Tools/PacemarkQA" "$fixture/bin"
cp "$scripts/qa/display-smoke.sh" "$fixture/Scripts/qa/"
cp "$scripts/clean-test-preferences.sh" "$fixture/Scripts/"
touch "$fixture/Scripts/check-test-preferences.sh"
chmod +x "$fixture/Scripts/check-test-preferences.sh"
printf '#!/bin/sh\ntouch "$LEDGER_RHYTHM_RAN"\n' > "$fixture/Scripts/qa/ledger-rhythm.sh"
chmod +x "$fixture/Scripts/qa/ledger-rhythm.sh"

printf '#!/bin/sh\nexit 0\n' > "$fixture/bin/swift"
chmod +x "$fixture/bin/swift"
export PATH="$fixture/bin:$PATH" HOME="$fixture/home"
cat > "$fixture/Scripts/qa/display_session.py" <<'PY'
import os
from pathlib import Path
import sys

profiles = Path(os.environ['FAKE_PROFILES'])
first = not list(profiles.iterdir())
case = os.environ['SMOKE_CASE']
if case == 'skip' or (case == 'skip-second' and not first):
    sys.exit(77)
if first:
    (profiles / 'Pacemark QA Fixture-12345678-9abc-4abc-8abc-0123456789ab.icc').touch()
elif case == 'leak':
    (profiles / 'Pacemark QA-12345678-9abc-4abc-8abc-0123456789ab.icc').touch()
PY

for case in reuse display-only leak skip skip-second; do
    export SMOKE_CASE="$case" FAKE_PROFILES="$fixture/profiles-$case"
    export LEDGER_RHYTHM_RAN="$fixture/ledger-$case-ran"
    mkdir "$FAKE_PROFILES"
    guard="$fixture/Scripts/check-test-preferences.sh"
    sed "s|^profiles=.*|profiles=\"$FAKE_PROFILES\"|" "$scripts/check-test-preferences.sh" > "$guard"
    status=0
    if [[ "$case" == display-only ]]; then
        "$fixture/Scripts/qa/display-smoke.sh" --display-only > "$fixture/log" 2>&1 || status=$?
    else
        "$fixture/Scripts/qa/display-smoke.sh" > "$fixture/log" 2>&1 || status=$?
    fi
    case "$case" in reuse|display-only) expected=0 ;; skip) expected=77 ;; *) expected=1 ;; esac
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
    if [[ $case == reuse ]]; then
        test -f "$LEDGER_RHYTHM_RAN"
    else
        test ! -e "$LEDGER_RHYTHM_RAN"
    fi
done
echo 'Display smoke tests first registration, strict reuse and unsupported hosts.'
