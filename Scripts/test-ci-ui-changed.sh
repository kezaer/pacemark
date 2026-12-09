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
GITHUB_EVENT_NAME=push bash -c '[[ $(Scripts/ci-ui-changed.sh) == true ]]' || { echo "push to main must run screen QA" >&2; exit 1; }
echo "ci-ui-changed self-test passed"
