#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
check() {
    local expected=$1; shift
    local got
    got=$(printf '%s\n' "$@" | Scripts/ci-ui-changed.sh --files)
    [[ $got == "$expected" ]] || { echo "ci-ui-changed: expected $expected for: $*  (got $got)" >&2; exit 1; }
}
check false README.md docs/ci.md
check false Sources/PacemarkCore/AgentAccess/AgentPaceReport.swift Tests/PacemarkCoreTests/AgentT3InstancesTests.swift
check false Scripts/ci_tool.py .xiabo/recipes.json .github/workflows/release.yml
check true Sources/PacemarkApp/UI/Ledger/LedgerSpendTable.swift
check true Sources/PacemarkCore/Models/BrandColorValues.swift
check true docs/ci.md Sources/PacemarkSharedUI/DesignSystem/PDS.swift
check true Scripts/qa/ledger-geometry.py
check true .github/workflows/ci.yml
check true Scripts/build-app.sh
check true Pacemark.xcodeproj/project.pbxproj
check true
# A batch commit on a branch other than main is diffed against its own captured base, given as
# --base or as the Pacemark-CI-Base trailer ci.sh writes, never against origin/main.
(
    unset GITHUB_EVENT_NAME PACEMARK_CI_FORCE_UI  # the fixture checks the diff, not the push/force overrides
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@invalid
    mkdir -p "$tmp/Scripts" "$tmp/Sources/PacemarkApp" "$tmp/docs"
    cp Scripts/ci-ui-changed.sh "$tmp/Scripts/"
    cd "$tmp"
    git init -q -b main
    echo a > docs/a.md; git add -A; git commit -q -m main
    git update-ref refs/remotes/origin/main HEAD
    git checkout -q -b release
    echo 'let x = 1' > Sources/PacemarkApp/View.swift; git add -A; git commit -q -m "release UI work"
    base=$(git rev-parse HEAD)
    echo b > docs/b.md; git add -A
    docs_only=$(git commit-tree "$(git write-tree)" -p "$base" -m "CI batch" -m "Pacemark-CI-Base: $base")
    [[ $(Scripts/ci-ui-changed.sh --rev "$docs_only") == false ]] || { echo "trailer base ignored" >&2; exit 1; }
    [[ $(Scripts/ci-ui-changed.sh --rev "$docs_only" --base "$base") == false ]] || { echo "--base ignored" >&2; exit 1; }
    [[ $(GITHUB_EVENT_NAME=push Scripts/ci-ui-changed.sh --rev "$docs_only") == true ]] || { echo "push must run screen QA" >&2; exit 1; }
    plain=$(git commit-tree "$(git write-tree)" -p "$base" -m "no trailer")
    [[ $(Scripts/ci-ui-changed.sh --rev "$plain") == true ]] || { echo "origin/main fallback changed" >&2; exit 1; }
    echo 'let y = 2' > Sources/PacemarkApp/View.swift; git add -A
    ui=$(git commit-tree "$(git write-tree)" -p "$base" -m "CI batch" -m "Pacemark-CI-Base: $base")
    [[ $(Scripts/ci-ui-changed.sh --rev "$ui") == true ]] || { echo "batch UI change skipped" >&2; exit 1; }
)
GITHUB_EVENT_NAME=push bash -c '[[ $(Scripts/ci-ui-changed.sh) == true ]]' || { echo "push to main must run screen QA" >&2; exit 1; }
echo "ci-ui-changed self-test passed"
