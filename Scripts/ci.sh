#!/bin/bash
# One front door for CI: run the ci.yml jobs on GitHub or locally through Xiabo.
# See docs/ci.md. `Scripts/ci.sh --help` lists the commands.
set -euo pipefail
exec python3 -B "$(cd "$(dirname "$0")" && pwd)/ci_tool.py" "$@"
