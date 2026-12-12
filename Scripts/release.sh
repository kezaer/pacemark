#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# == 1 && $1 == protocol ]]; then
  echo "commit-scoped-v1"
  exit 0
fi
source Scripts/release-common.sh
action=${1:-}
tag=${2:-}
[[ $action =~ ^(preflight|package|publish|promote)$ && $tag =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] \
  || die "Usage: release.sh preflight|package|publish|promote vX.Y.Z [--candidate] [--build N] [--notes FILE]"
shift 2
candidate=false
requested_build=
notes_file=
while (($#)); do
  case "$1" in
    --candidate) [[ $action == package ]] || die "--candidate requires package"; candidate=true; shift ;;
    --build) requested_build=${2:?Missing build}; shift 2 ;;
    --notes) notes_file=${2:?Missing notes file}; shift 2 ;;
    *) die "Unexpected option $1" ;;
  esac
done
[[ -z $requested_build || $requested_build =~ ^[1-9][0-9]*$ ]] || die "Invalid build: $requested_build"
version=${tag#v}
name=Pacemark-$version.dmg
prefix=https://github.com/$repo/releases/download/$tag/
head=$(git rev-parse HEAD)
revision=$head
if [[ $action == promote && ${PACEMARK_PROMOTE_VERIFIED_LOCALLY:-} == 1 ]]; then
  revision=$(git rev-parse --verify "refs/tags/$tag^{commit}")
fi
out="$PWD/dist/$tag/$revision"
work="$PWD/.xcode-derived/release/$tag/$revision"
if $candidate; then
  out="$PWD/dist/candidates/$tag/$head"
  work="$PWD/.xcode-derived/release/candidates/$tag/$head"
fi
mkdir -p "$work"
if [[ ${PACEMARK_RELEASE_LOCKED:-} != "$PWD" ]]; then
  exec python3 - "$PWD" "$action" "$tag" "$candidate" "$requested_build" "$notes_file" <<'PYLOCK'
import fcntl, os, sys
root, action, tag, candidate, build, notes = sys.argv[1:]
fd = os.open(os.path.join(root, '.xcode-derived/release/lock'), os.O_CREAT | os.O_RDWR, 0o600)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit("Another release command is using this checkout")
os.set_inheritable(fd, True)
os.environ['PACEMARK_RELEASE_LOCKED'] = root
args = ['bash', os.path.join(root, 'Scripts/release.sh'), action, tag]
if candidate == 'true':
    args += ['--candidate']
if build:
    args += ['--build', build]
if notes:
    args += ['--notes', notes]
os.execv('/bin/bash', args)
PYLOCK
fi
git diff --quiet HEAD || die "Modified release checkout"
if [[ $action == package ]] && $candidate; then
  [[ -z $(git status --porcelain) ]] || die "Modified candidate checkout"
elif [[ $action != preflight && ${PACEMARK_PROMOTE_VERIFIED_LOCALLY:-} != 1 ]]; then
  require_origin
  [[ $(git rev-parse "refs/tags/$tag^{commit}") == "$head" ]] || die "Check out the release tag"
  remote_tag=$(retry_read git ls-remote --refs origin "refs/tags/$tag" | cut -f1)
  [[ $remote_tag == "$(git rev-parse "refs/tags/$tag")" ]] || die "Tag differs from origin"
  git merge-base --is-ancestor HEAD origin/main || die "Tag is outside the default branch"
elif [[ $action != preflight ]]; then
  [[ $action == promote ]] || die "Local verification mode is only for Linux promotion"
  require_origin
  git merge-base --is-ancestor "refs/tags/$tag^{commit}" HEAD || die "Tag is outside the default branch"
fi
if [[ $action != preflight ]] && ! $candidate; then
  tagged_build=$(release_tag_build)
  [[ -z $requested_build || $requested_build == "$tagged_build" ]] || die "Requested build differs from $tag"
  requested_build=$tagged_build
fi
use_openssl

preflight() {
  require_tools codesign security xcrun xcodebuild xcodegen jq ditto hdiutil lipo plutil spctl curl shasum
  xcodebuild -version | grep -E '^Xcode 27(\.|$)' || die "Select Xcode 27"
  source Scripts/codesign-identity.sh
  local identity proof
  identity=$(pacemark_newest_identity_sha "$display")
  [[ -n $identity && $(pacemark_identity_name_for_sha "$identity") == "$display" ]] || die "Missing Developer ID"
  proof=$(mktemp -d "$work/signing.XXXXXX")
  cp /usr/bin/true "$proof/probe"
  if ! codesign --force --timestamp=none --sign "$identity" "$proof/probe"; then
    rm -rf "$proof"
    die "Developer ID signing key is unavailable"
  fi
  rm -rf "$proof"
  retry_read xcrun notarytool history --keychain-profile pacemark-notary --output-format json >/dev/null
  Scripts/build-app.sh --deps-only
  [[ $("$sparkle/bin/generate_keys" --account pacemark -p) == "$pub" ]] \
    || die "Sparkle key for account pacemark is missing or does not match the app"
}

# Validate the public contract again after downloading from the draft or public release.
validate() {
  local dir=$1 build=$2
  [[ $(cat "$dir/$name.sha256") == "$(cd "$dir" && shasum -a 256 "$name")" ]] || die "Checksum mismatch"
  python3 -I - "$dir/appcast.xml" "$prefix$name" "$dir/$name" "$version" "$build" "$revision" <<'PY'
import base64, os, sys, xml.etree.ElementTree as ET
path, url, dmg, version, build, revision = sys.argv[1:]
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
item, = ET.parse(path).findall('./channel/item')
enc, = item.findall('enclosure')
assert item.findtext(ns+'shortVersionString') == version
if item.findtext(ns+'version') != build:
    sys.exit("Appcast build differs from the expected release build")
if item.findtext('{https://github.com/kezaer/pacemark}sourceRevision') != revision:
    sys.exit("Appcast source revision differs from the release commit")
assert item.findtext(ns+'minimumSystemVersion') in ('15', '15.0', '15.0.0')
assert enc.get('url') == url and int(enc.get('length')) == os.path.getsize(dmg)
signature = enc.attrib[ns+'edSignature']
assert len(base64.b64decode(signature, validate=True)) == 64
print(signature)
PY
}

notarize() {
  local input=$1 ticket=$2 id status
  local args=(--keychain-profile pacemark-notary)
  if [[ ! -s $ticket ]]; then
    echo "Submitting $(basename "$input") for notarization"
    xcrun notarytool submit "$input" "${args[@]}" --output-format json > "$ticket.tmp"
    jq -er .id "$ticket.tmp"
    mv "$ticket.tmp" "$ticket"
  fi
  id=$(jq -er .id "$ticket")
  if [[ ! -s $ticket.result ]] || ! jq -e '.status == "Accepted"' "$ticket.result" >/dev/null; then
    echo "Waiting for Apple notarization of $(basename "$input") ($id)"
    retry_read --deadline 300 xcrun notarytool wait "$id" "${args[@]}" --timeout 5m \
      --output-format json > "$ticket.result.tmp"
    mv "$ticket.result.tmp" "$ticket.result"
  fi
  status=$(jq -er .status "$ticket.result")
  echo "$id $status"
  if [[ $status != Accepted ]]; then
    retry_read xcrun notarytool log "$id" "${args[@]}" "$ticket.log"
    die "Apple returned $status. See $ticket.log"
  fi
}

require_bundle_stamp() {
  local plist="$1/Contents/Info.plist" build=$2
  [[ $(plutil -extract PacemarkSourceRevision raw "$plist" 2>/dev/null) == "$revision" ]] \
    || die "Bundle $1 has no matching source revision for $revision"
  [[ $(plutil -extract CFBundleVersion raw "$plist") == "$build" ]] \
    || die "Bundle $1 does not have build $build"
}

audit_app() {
  local app=$1 build=$2 path details entitlements
  local framework="Contents/Frameworks/Sparkle.framework/Versions/B"
  local plist="$app/Contents/Info.plist"
  [[ $(plutil -extract SUFeedURL raw "$plist") == "$feed" ]]
  [[ $(plutil -extract SUPublicEDKey raw "$plist") == "$pub" ]]
  [[ $(plutil -extract CFBundleIdentifier raw "$plist") == com.kezaer.pacemark ]]
  [[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "$version" ]]
  require_bundle_stamp "$app" "$build"
  if plutil -extract PacemarkBuildDescription raw "$plist" >/dev/null 2>&1; then
    die "Signed bundle has a development label"
  fi
  [[ $(plutil -extract LSMinimumSystemVersion raw "$plist") == 15.0 ]]
  while IFS= read -r -d '' path; do
    case "${path#"$app"/}" in
      Contents/MacOS/Pacemark|"$framework"/Autoupdate|"$framework"/Sparkle) ;;
      "$framework"/Updater.app/Contents/MacOS/Updater) ;;
      "$framework"/XPCServices/Installer.xpc/Contents/MacOS/Installer) ;;
      "$framework"/XPCServices/Downloader.xpc/Contents/MacOS/Downloader) ;;
      *) die "Unexpected executable: $path" ;;
    esac
    details=$(codesign -dvvv "$path" 2>&1)
    grep -q '^TeamIdentifier=46DQYGR8QP$' <<< "$details"
    grep -q '^Timestamp=' <<< "$details"
    grep -q '(runtime)' <<< "$details"
    entitlements=$(codesign -d --entitlements - --xml "$path" 2>/dev/null)
    [[ $entitlements != *'<key>'* ]] || die "Unexpected executable entitlement: $path"
  done < <(find "$app" -type f -perm -111 -print0)
}

package() {
  local stage="$work/disk" app="$work/disk/Pacemark.app" payload="$work/payload"
  local identity dmg="$payload/$name" plist="$app/Contents/Info.plist" tools="$sparkle/bin"
  local unsigned="$work/unsigned" build
  if [[ ! -s $work/build ]]; then
    build=$requested_build
    if [[ -z $build ]]; then
      read_feed "$work/current.xml"
      build=$(next_build "$work/current.xml")
    fi
    printf '%s\n' "$build" > "$work/build.tmp"
    mv "$work/build.tmp" "$work/build"
  fi
  build=$(cat "$work/build")
  [[ -z $requested_build || $build == "$requested_build" ]] || die "Cached package uses build $build"
  if [[ ! -f $work/notes.md ]]; then
    if [[ -n $notes_file ]]; then cp "$notes_file" "$work/notes.tmp"
    else printf 'Pacemark %s\n' "$version" > "$work/notes.tmp"
    fi
    mv "$work/notes.tmp" "$work/notes.md"
  fi
  if [[ -n $notes_file ]]; then cmp "$notes_file" "$work/notes.md" || die "Notes changed during this release"; fi
  if [[ -d $out ]]; then
    verify_pair "$out" "$build"
    return
  fi
  Scripts/build-app.sh --deps-only
  source Scripts/codesign-identity.sh
  identity=$(pacemark_newest_identity_sha "$display")
  [[ -n $identity && $(pacemark_identity_name_for_sha "$identity") == "$display" ]] || die "Missing Developer ID"
  mkdir -p "$stage" "$payload"
  if [[ ! -f $work/app.zip ]]; then
    if [[ ! -d $unsigned ]]; then
      xcodegen generate
      git diff --exit-code -- Pacemark.xcodeproj
      xcodebuild -project Pacemark.xcodeproj -scheme Pacemark -configuration Release -quiet \
        -destination 'generic/platform=macOS' -derivedDataPath .xcode-derived ARCHS=arm64 \
        MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
        CODE_SIGNING_ALLOWED=NO ENABLE_HARDENED_RUNTIME=YES build
      rm -rf "$work/unsigned.tmp"
      ditto .xcode-derived/Build/Products/Release/Pacemark.app "$work/unsigned.tmp/Pacemark.app"
      rm -rf "$work/unsigned.tmp/Pacemark.app/Contents/PlugIns/PacemarkAppTests.xctest"
      plutil -insert PacemarkSourceRevision -string "$revision" "$work/unsigned.tmp/Pacemark.app/Contents/Info.plist"
      mv "$work/unsigned.tmp" "$unsigned"
    fi
    require_bundle_stamp "$unsigned/Pacemark.app" "$build"
    rm -rf "$app"
    ditto "$unsigned/Pacemark.app" "$app"
    [[ -z $(find "$app" -name '*.appex') ]] || die "Unexpected extension"
    [[ $(lipo -archs "$app/Contents/MacOS/Pacemark") == arm64 ]] || die "Expected arm64"
    [[ $(plutil -extract CFBundleIdentifier raw "$plist") == com.kezaer.pacemark ]] || die "Wrong bundle"
    [[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "$version" ]] || die "Tag/version mismatch"
    plutil -replace SUFeedURL -string "$feed" "$plist"
    plutil -replace SUPublicEDKey -string "$pub" "$plist"
    plutil -replace SUEnableAutomaticChecks -bool YES "$plist"
    plutil -replace SUAllowsAutomaticUpdates -bool YES "$plist"
    plutil -replace SUAutomaticallyUpdate -bool NO "$plist"
    cp LICENSE NOTICE "$app/Contents/Resources/"
    cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE"
    local framework="$app/Contents/Frameworks/Sparkle.framework" child
    local nested=()
    for child in Autoupdate Updater.app XPCServices/{Installer,Downloader}.xpc; do
      nested+=("$framework/Versions/B/$child")
    done
    for child in "${nested[@]}" "$framework" "$app"; do
      codesign_with_timestamp --force --options runtime --sign "$identity" "$child"
    done
    audit_app "$app" "$build"
    codesign --verify --deep --strict "$app"
    ditto -c -k --sequesterRsrc --keepParent "$app" "$work/app.tmp.zip"
    mv "$work/app.tmp.zip" "$work/app.zip"
  fi
  notarize "$work/app.zip" "$work/app.json"
  if [[ ! -f $dmg ]]; then
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    cp LICENSE NOTICE "$stage/"
    ln -snf /Applications "$stage/Applications"
    hdiutil_create_with_retry -ov -volname Pacemark -srcfolder "$stage" -fs APFS -format UDZO "$work/new.dmg"
    codesign_with_timestamp --force --sign "$identity" "$work/new.dmg"
    mv "$work/new.dmg" "$dmg"
  fi
  notarize "$dmg" "$work/dmg.json"
  if ! xcrun stapler validate "$dmg"; then xcrun stapler staple "$dmg"; fi
  xcrun stapler validate "$dmg"
  rm -f "$payload/appcast.xml"
  "$tools/generate_appcast" --account pacemark --maximum-deltas 0 --download-url-prefix "$prefix" "$payload"
  python3 -I Scripts/release-metadata.py notes "$payload/appcast.xml" "$work/notes.md" "$revision"
  (cd "$payload" && shasum -a 256 "$name" > "$name.sha256")
  verify_pair "$payload" "$build"
  mkdir -p "$(dirname "$out")"
  local ready
  ready=$(mktemp -d "dist/.ready.XXXXXX")
  cp "$dmg" "$dmg.sha256" "$payload/appcast.xml" "$ready/"
  mv "$ready" "$out"
}

verify_pair() {
  local dir=$1 build=$2 signature mount
  signature=$(validate "$dir" "$build")
  # SubjectPublicKeyInfo for Ed25519 has a fixed 12-byte DER header.
  python3 - "$pub" "$signature" "$work" <<'PY'
import base64, pathlib, sys
key, signature, directory = sys.argv[1:]
p = pathlib.Path(directory)
(p/'public.der').write_bytes(bytes.fromhex('302a300506032b6570032100') + base64.b64decode(key))
(p/'signature.bin').write_bytes(base64.b64decode(signature))
PY
  "${OPENSSL:-openssl}" pkeyutl -verify -pubin -keyform DER -inkey "$work/public.der" \
    -rawin -in "$dir/$name" -sigfile "$work/signature.bin"
  if [[ ${PACEMARK_PROMOTE_VERIFIED_LOCALLY:-} == 1 ]]; then return; fi
  xcrun stapler validate "$dir/$name"
  spctl -a -t open --context context:primary-signature -vv "$dir/$name" 2>&1 | tee "$work/dmg.assessment"
  grep -Fx 'source=Notarized Developer ID' "$work/dmg.assessment"
  (
    mount=$(mktemp -d)
    trap 'hdiutil detach "$mount" >/dev/null 2>&1 || true; rmdir "$mount"' EXIT
    hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dir/$name"
    local app="$mount/Pacemark.app" legal
    audit_app "$app" "$build"
    codesign --verify --deep --strict "$app"
    spctl -a -t exec -vv "$app" 2>&1 | tee "$work/app.assessment"
    grep -Fx 'source=Notarized Developer ID' "$work/app.assessment"
    xcrun stapler validate "$app"
    [[ $(readlink "$mount/Applications") == /Applications ]]
    for legal in LICENSE NOTICE; do
      cmp "$legal" "$mount/$legal"
      cmp "$legal" "$app/Contents/Resources/$legal"
    done
  )
}

fetch_public() {
  local dir=$1 asset
  mkdir -p "$dir"
  for asset in "$name" "$name.sha256" appcast.xml; do
    retry_read curl -fsSL --connect-timeout 10 --max-time 45 "$prefix$asset" -o "$dir/$asset.tmp"
    mv "$dir/$asset.tmp" "$dir/$asset"
  done
  verify_pair "$dir" "$requested_build"
}

publish() {
  local remote asset manifest state size details local_size problems build=$requested_build
  manifest=$(release_manifest) || die "Couldn't check the GitHub release for $tag"
  if [[ -n $manifest ]] && jq -e '.draft == false' <<<"$manifest" >/dev/null; then
    fetch_public "$work/public"
    echo "$tag is already published"
    return
  fi
  verify_pair "$out" "$build"
  python3 -I Scripts/qa/live-smoke.py --verify ".build/live-smoke/$head/report.json" "$head" "$version" "$build"
  check_build "$out"
  if [[ -z $manifest ]]; then
    {
      printf 'Download %s for Apple silicon. [Corresponding source](https://github.com/%s/tree/%s).\n\n' "$name" "$repo" "$tag"
      cat "$work/notes.md"
    } > "$work/release-body.md"
    gh release create "$tag" -R "$repo" --verify-tag --draft --title "Pacemark $version" \
      --notes-file "$work/release-body.md"
    manifest='{"assets":[]}'
  fi
  remote=$(mktemp -d "$work/assets.XXXXXX")
  for asset in "$name" "$name.sha256" appcast.xml; do
    details=$(jq -r --arg name "$asset" '.assets[] | select(.name == $name) | [.state, .size] | @tsv' <<<"$manifest")
    if [[ -n $details ]]; then
      read -r state size <<<"$details"
      local_size=$(wc -c < "$out/$asset")
      if [[ $state == starter || $size -ne $local_size ]]; then
        gh release delete-asset "$tag" "$asset" -R "$repo" --yes
        details=''
      fi
    fi
    if [[ -z $details ]]; then
      gh release upload "$tag" -R "$repo" "$out/$asset"
    fi
    retry_read gh release download "$tag" -R "$repo" -p "$asset" -D "$remote" --clobber
    cmp "$out/$asset" "$remote/$asset" || die "Draft has a different $asset"
  done
  manifest=$(release_manifest) || die "Couldn't recheck the GitHub draft for $tag"
  [[ -n $manifest ]] && jq -e '.draft == true' <<<"$manifest" >/dev/null || die "GitHub draft disappeared or changed before publishing $tag"
  problems=$(jq -r --arg dmg "$name" '
    [$dmg, ($dmg + ".sha256"), "appcast.xml"] as $expected
    | .assets as $assets
    | ($assets[] | .name as $name | select($expected | index($name) | not) | "Unexpected draft asset: \(.name)"),
      ($expected[] as $name | [$assets[] | select(.name == $name)]
        | select(length != 1 or .[0].state != "uploaded") | "Expected one uploaded draft asset: \($name)")
  ' <<<"$manifest")
  [[ -z $problems ]] || die "$problems"
  gh release edit "$tag" -R "$repo" --draft=false
  rm -rf "$remote"
}

check_build() {
  local remote=$1
  read_feed "$work/current.xml"
  if [[ -f $work/current.xml ]]; then
    python3 -I Scripts/release-metadata.py monotonic "$work/current.xml" "$remote/appcast.xml"
  fi
}

promote() {
  local remote="$work/public"
  fetch_public "$remote"
  if [[ ${PACEMARK_PROMOTE_VERIFIED_LOCALLY:-} == 1 ]]; then
    local asset_sha asset_size
    asset_sha="sha256:$(shasum -a 256 "$remote/$name" | cut -d' ' -f1)"
    asset_size=$(wc -c < "$remote/$name")
    retry_read gh api "repos/$repo/releases/tags/$tag" | jq -e \
      --arg name "$name" --arg digest "$asset_sha" --argjson size "$((asset_size))" '
      .draft == false and any(.assets[]; .name == $name and .state == "uploaded"
        and .digest == $digest and .size == $size)
    ' >/dev/null || die "Published DMG asset does not match the verified digest and size"
  fi
  check_build "$remote"
  mkdir -p dist/pages
  [[ -z $(find dist/pages -mindepth 1 ! -name appcast.xml -print -quit) ]] || die "Unexpected Pages artifact"
  cp "$remote/appcast.xml" dist/pages/
}

case $action in
  preflight) preflight ;;
  package) package ;;
  publish) publish ;;
  promote) promote ;;
  *) die "Unknown subcommand" ;;
esac
