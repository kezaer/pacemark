#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
exec python3 -B Scripts/layout_literals.py "$@"
