#!/bin/bash
# Run the pre-push checks against the committed branch.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -B Scripts/precheck.py "$@"
