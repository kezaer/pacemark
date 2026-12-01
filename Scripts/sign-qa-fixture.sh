#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/codesign-identity.sh
source Scripts/communication-signing.sh

app=$1
profile=$2
identity=$(pacemark_newest_identity_sha "$pacemark_developer_id_name")
[[ -n $identity ]] || { echo "Missing Pacemark Developer ID Application identity" >&2; exit 1; }
options=(--options runtime --timestamp=none)

while IFS= read -r -d '' dylib; do
  codesign --force --sign "$identity" "${options[@]}" "$dylib"
done < <(find "$app" -type f -name '*.dylib' -print0)
while IFS= read -r -d '' framework; do
  codesign --force --sign "$identity" "${options[@]}" --deep "$framework"
done < <(find "$app/Contents/Frameworks" -maxdepth 1 -type d -name '*.framework' -print0)
pacemark_sign_communication_host "$app" "$profile" "$identity" "${options[@]}"
codesign --verify --deep --strict "$app"
