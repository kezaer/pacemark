#!/bin/bash
# Xiabo entry point. The worker's state and the workflow shell steps stay separate.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -B Scripts/ci_workspace.py "$@"
