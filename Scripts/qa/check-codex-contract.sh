#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if ! codex=$(command -v codex); then
    echo 'SKIP: Codex CLI is unavailable.'
    exit 0
fi
root=$(mktemp -d "${TMPDIR:-/tmp}/pacemark-codex-schema.XXXXXX")
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/home" "$root/schema"
export CODEX_HOME="$root/home"
if ! "$codex" app-server generate-json-schema --help > "$root/help" 2>&1 ||
    ! grep -q -- '--out' "$root/help"; then
    echo 'SKIP: This Codex CLI does not support app-server JSON schema generation.'
    exit 0
fi
args=(--out "$root/schema")
if grep -q -- '--experimental' "$root/help"; then args+=(--experimental); fi
"$codex" app-server generate-json-schema "${args[@]}"
PACEMARK_CODEX_SCHEMA="$root/schema" Scripts/check-test-preferences.sh \
    swift test --filter installedCodexSchemaMatchesPacemark
