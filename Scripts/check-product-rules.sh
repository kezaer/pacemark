#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 0 ]]; then
    set -- origin/main
fi
python3 Scripts/product_rules.py "$@"
