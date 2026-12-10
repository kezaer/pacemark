#!/bin/bash
# Prints "true" when a change needs the live screen QA job, "false" when every changed file is on
# the known non-UI list below. Pushes to main, a missing base and anything unrecognised print "true".
#   ci-ui-changed.sh               HEAD (a PR merge result: its first parent is the base)
#   ci-ui-changed.sh --rev SHA     the same for another commit
#   ci-ui-changed.sh --base SHA    diff against this base (a `ci.sh local --prs` batch)
# A commit whose message carries a `Pacemark-CI-Base: SHA` trailer (the batch commits ci.sh
# builds) is diffed against that base, so the Xiabo replay in ci-local.sh needs no flag.
#   ci-ui-changed.sh --files       read paths from stdin instead of git (for tests)
set -euo pipefail
cd "$(dirname "$0")/.."

# Paths that cannot change what the app draws. Keep this list narrow: shared models, UI,
# resources, the app build and the QA tooling all run screen QA.
non_ui() {
    case "$1" in
        *.md|docs/*|LICENSE|NOTICE) return 0 ;;
        .github/workflows/release.yml|.xiabo/*) return 0 ;;
        Scripts/ci.sh|Scripts/ci_tool.py|Scripts/ci-local.sh|Scripts/ci-ui-changed.sh|Scripts/test-ci-tool.sh|Scripts/test-ci-ui-changed.sh) return 0 ;;
        Scripts/release.sh|Scripts/bump-homebrew-tap.sh|Scripts/dev-run.sh) return 0 ;;
        Sources/PacemarkCore/AgentAccess/*|Sources/PacemarkCore/Providers/*) return 0 ;;
        Tests/PacemarkCoreTests/*) return 0 ;;
        *) return 1 ;;
    esac
}

decide() {
    local any=false path
    while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        any=true
        non_ui "$path" || { echo true; return; }
    done
    # An empty diff proves nothing about what changed, so it runs the job.
    if $any; then echo false; else echo true; fi
}

rev=HEAD
base=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --files) decide; exit 0 ;;
        --rev) rev=${2:?--rev needs a commit}; shift 2 ;;
        --base) base=${2:?--base needs a commit}; shift 2 ;;
        *) echo "Usage: ci-ui-changed.sh [--rev SHA] [--base SHA] | --files" >&2; exit 64 ;;
    esac
done

if [[ ${GITHUB_EVENT_NAME:-} == push || ${PACEMARK_CI_FORCE_UI:-} == 1 ]]; then echo true; exit 0; fi
if [[ -z $base ]]; then
    base=$(git log -1 --format='%(trailers:key=Pacemark-CI-Base,valueonly)' "$rev" | head -n 1 | tr -d '[:space:]')
fi
if [[ -n $base ]]; then
    git rev-parse --verify --quiet "$base^{commit}" >/dev/null || { echo true; exit 0; }
elif [[ $(git rev-list --parents -n 1 "$rev" | wc -w) -ge 3 ]]; then
    base="$rev^1"
elif git rev-parse --verify --quiet origin/main >/dev/null; then
    base=$(git merge-base origin/main "$rev")
else
    echo true; exit 0
fi
git diff --name-only "$base" "$rev" | decide
