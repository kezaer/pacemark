#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
exec Scripts/check-test-preferences.sh --allow-qa-profile python3 -B Scripts/qa/rendered_matrix.py "$@"
