#!/bin/bash
# Fast checks shared by precheck and the Swift package CI job.
set -euo pipefail
cd "$(dirname "$0")/.."
base=${1:-${PACEMARK_CI_BASE:-origin/main}}
if [[ -n ${GITHUB_EVENT_PATH:-} && -z ${1:-} ]]; then
    base=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("pull_request", {}).get("base", {}).get("sha", "origin/main"))' < "$GITHUB_EVENT_PATH")
fi
Scripts/check-pacemark-copy.sh
Scripts/test-pacemark-copy.sh
Scripts/check-codex-home.sh
Scripts/check-no-credential-reads.sh --self-test
Scripts/check-no-credential-reads.sh
Scripts/check-design-system.sh
Scripts/test-design-system.sh
Scripts/check-product-rules.sh "$base"
Scripts/check-stored-state.sh "$base"
Scripts/check-product-lints.sh
Scripts/test-product-rules.sh
Scripts/test-stored-state.sh
Scripts/check-test-preferences.sh python3 -B Scripts/test-release-metadata.py
Scripts/test-ci-tool.sh
python3 -B Scripts/qa/test-display-session.py
Scripts/qa/test-require-live.sh
Scripts/qa/test-display-smoke.sh
Scripts/qa/test-ui-pass.sh
Scripts/check-test-preferences.sh python3 -B Scripts/qa/test-live-smoke.py
Scripts/test-clean-test-preferences.sh
bash Scripts/test-stamp-local-version.sh
Scripts/check-layout-literals.sh --self-test
Scripts/check-layout-literals.sh --report | tail -n 1
if [[ ${GITHUB_ACTIONS:-} == true ]]; then
    command -v xcodegen >/dev/null || brew install xcodegen
fi
Scripts/test-xcode-project.sh
