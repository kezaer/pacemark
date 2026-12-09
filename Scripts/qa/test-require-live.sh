#!/bin/bash
# Self-test: live QA that reports "infrastructure unavailable" (exit 77) fails in CI with the
# reason and is only skipped outside CI, and no workflow step swallows that exit again.
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
root=$(dirname "$scripts")
wrapper="$scripts/qa/require-live.sh"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT

cat > "$fixture/step" <<'SH'
#!/bin/bash
echo "starting live step"
echo "Accessibility permission required for python3.14 (/Runner/python/bin/python3.14)" >&2
echo "SKIP: This macOS session cannot create a Pacemark virtual display."
exit "$STEP_STATUS"
SH
chmod +x "$fixture/step"

fail() { cat "$fixture/log" >&2; echo "$1" >&2; exit 1; }

# run <CI value or -> <GITHUB_ACTIONS value or -> <step status>
run() {
    status=0
    : > "$fixture/summary"
    env -u CI -u GITHUB_ACTIONS ${1:+${1/#-/}} ${2:+${2/#-/}} \
        STEP_STATUS="$3" GITHUB_STEP_SUMMARY="$fixture/summary" \
        "$wrapper" "Ledger rhythm geometry" -- "$fixture/step" > "$fixture/log" 2>&1 || status=$?
}
expect() {
    [[ $status == "$1" ]] || fail "$2: exit $status, expected $1"
}

# CI, unavailable: fails with one clear line carrying the label and the specific reason.
for ci in CI=true GITHUB_ACTIONS=true; do
    if [[ $ci == CI=true ]]; then run "$ci" - 77; else run - "$ci" 77; fi
    expect 1 "$ci unavailable"
    grep -Fxq 'live QA could not run: Ledger rhythm geometry: Accessibility permission required for python3.14 (/Runner/python/bin/python3.14)' "$fixture/log" \
        || fail "$ci: missing the reason line"
    grep -Fq 'live QA could not run: Ledger rhythm geometry' "$fixture/summary" || fail "$ci: step summary missing the reason"
    [[ "$(tail -n 2 "$fixture/log" | head -n 1)" == live\ QA\ could\ not\ run:* ]] || fail "$ci: reason is not at the log tail"
done

# Outside CI the step is skipped, loudly, and exits 0.
run - - 77
expect 0 "non-CI unavailable"
grep -Fq 'SKIPPED (not CI): live QA could not run: Ledger rhythm geometry' "$fixture/log" || fail "non-CI skip notice missing"

# Real results pass through in both modes: success stays green, failures stay failures.
for ci in CI=true -; do
    run "$ci" - 0; expect 0 "$ci success"
    ! grep -Fq 'could not run' "$fixture/log" || fail "$ci: success mentions a skip"
    run "$ci" - 1; expect 1 "$ci failure"
    run "$ci" - 3; expect 3 "$ci other status"
done
run - - 64 || true; expect 64 "usage-style status"

# The wrapper insists on a label and a command.
status=0; "$wrapper" "label" > /dev/null 2>&1 || status=$?; [[ $status == 64 ]] || fail "bad usage returned $status"

# No workflow step may treat exit 77 as a pass again; live steps go through the wrapper.
cd "$root"
if grep -nE '== *77|!= *77|exit 77' .github/workflows/*.yml; then
    echo "A workflow step handles exit 77 itself; use Scripts/qa/require-live.sh" >&2; exit 1
fi
for step in 'display-smoke.sh --display-only' 'Scripts/qa/ledger-rhythm.sh' 'ledger-hover-tips.py' 'rendered-matrix.sh "$output" --profile smoke --live-only'; do
    grep -F "$step" .github/workflows/ci.yml | grep -Eq 'require-live' \
        || grep -B2 -F "$step" .github/workflows/ci.yml | grep -Fq 'require-live' \
        || { echo "ci.yml runs '$step' without Scripts/qa/require-live.sh" >&2; exit 1; }
done
echo 'Live QA that cannot run fails CI with its reason and only skips outside CI.'
