#!/bin/bash
# Fixture-only tests. This job does not launch a display, demo app or capture session.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${GITHUB_ACTIONS:-} == true ]]; then
    command -v magick >/dev/null || brew install imagemagick
fi
Scripts/check-test-preferences.sh bash Scripts/test-pacemark-install.sh
Scripts/check-test-preferences.sh swift test --package-path Tools/PacemarkQA
python3 -B Scripts/qa/test-rendered-layout.py
