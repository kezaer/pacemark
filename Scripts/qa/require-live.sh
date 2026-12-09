#!/bin/bash
# Run one live-window QA step and decide what "infrastructure unavailable" (exit 77) means.
#
#   Scripts/qa/require-live.sh "<what the step checks>" -- <command> [args...]
#
# Live QA needs an unlocked graphical session, a virtual display, Accessibility and Screen
# Recording. When the step reports that none of that is available (exit 77) it has checked
# nothing, so:
#   - in CI (CI=true or GITHUB_ACTIONS, set by GitHub and by Scripts/ci-local.sh) the job
#     fails with one line "live QA could not run: <step>: <reason>", so a runner without the
#     permissions can never report green;
#   - outside CI (a developer's ad-hoc run) the step is skipped with a notice and exits 0.
# Every other exit status passes through unchanged.
set -uo pipefail
[[ $# -ge 3 && "$2" == -- ]] || { echo "usage: $0 <label> -- <command> [args...]" >&2; exit 64; }
label=$1
shift 2

log=$(mktemp)
trap 'rm -f "$log"' EXIT
"$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
[[ "$status" == 77 ]] || exit "$status"

# The reason is the step's own explanation. Prefer the line that names the missing
# permission or session, then any line that says the display is unavailable.
reason=$(grep -iE 'permission|unlocked|active desktop' "$log" | tail -n 1 || true)
[[ -n "$reason" ]] || reason=$(grep -iE 'unavailable|cannot|could not|requires|SKIP:' "$log" | tail -n 1 || true)
reason=${reason#SKIP: }
reason=$(printf '%s' "${reason:-no reason reported}" | tr -d '\r' | cut -c1-300)

if [[ "${CI:-}" == true || -n "${GITHUB_ACTIONS:-}" ]]; then
    message="live QA could not run: $label: $reason"
    echo "$message" >&2
    echo "::error title=Live QA could not run::$message. Grant Accessibility and Screen Recording to the runner process on an unlocked graphical session, then rerun." >&2
    [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || echo "**$message**" >> "$GITHUB_STEP_SUMMARY"
    exit 1
fi
echo "SKIPPED (not CI): live QA could not run: $label: $reason" >&2
exit 0
