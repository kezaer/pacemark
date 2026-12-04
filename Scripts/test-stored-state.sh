#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -B Scripts/stored_state.py --self-test
