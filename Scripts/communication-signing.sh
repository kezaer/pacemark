#!/bin/bash
# Shared signing and auditing for the optional Developer ID capability.

pacemark_profile_entitlements() {
  local profile=$1 bundle_id=$2 identity=$3
  security cms -D -i "$profile" | python3 -c '
import datetime
import hashlib
import plistlib
import sys

bundle_id, identity = sys.argv[1:]
profile = plistlib.loads(sys.stdin.buffer.read())
entitlements = profile["Entitlements"]
app_id = entitlements.get("com.apple.application-identifier", "")
communication = "com.apple.developer.usernotifications.communication"
certificates = {hashlib.sha1(der).hexdigest() for der in profile.get("DeveloperCertificates", [])}
if (profile.get("ProvisionsAllDevices") is not True
        or app_id.partition(".")[2] != bundle_id
        or entitlements.get(communication) is not True
        or profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        or (identity and identity.lower() not in certificates)):
    sys.exit(f"Expected a current Developer ID communication profile for {bundle_id} and the signing identity")
result = {"com.apple.application-identifier": app_id, communication: True}
team = "com.apple.developer.team-identifier"
if team in entitlements:
    result[team] = entitlements[team]
plistlib.dump(result, sys.stdout.buffer)
' "$bundle_id" "$identity"
}

pacemark_sign_communication_host() (
  set -euo pipefail
  local app=$1 profile=$2 identity=$3
  shift 3
  local bundle_id scratch
  bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  pacemark_profile_entitlements "$profile" "$bundle_id" "$identity" > "$scratch/entitlements.plist"
  install -m 0644 "$profile" "$app/Contents/embedded.provisionprofile"
  codesign --force --sign "$identity" "$@" --entitlements "$scratch/entitlements.plist" "$app"
)

pacemark_audit_communication_host() (
  set -euo pipefail
  local app=$1 bundle_id=$2 profile=$3
  local scratch
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  pacemark_profile_entitlements "$profile" "$bundle_id" "" > "$scratch/expected.plist"
  codesign -d --entitlements - --xml "$app" > "$scratch/signed.plist" 2>/dev/null
  python3 -c '
import plistlib
import sys

with open(sys.argv[1], "rb") as expected, open(sys.argv[2], "rb") as signed:
    if plistlib.load(expected) != plistlib.load(signed):
        sys.exit("Pacemark signature entitlements do not match its embedded profile")
' "$scratch/expected.plist" "$scratch/signed.plist"
)
