# Sourced by the release commands.
repo=kezaer/pacemark
feed=https://kezaer.github.io/pacemark/appcast.xml
pub=CgeUbW5ihDn1NxWqJ1TW4lGPhb7lg5uuyEquG+bD8AA=
display='Developer ID Application: Nikolai Fateev (46DQYGR8QP)'
sparkle=.xcode-derived/SourcePackages/artifacts/sparkle/Sparkle
export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1
export GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}"

die() { echo "release: $*" >&2; exit 1; }

retry_read() { python3 -I Scripts/release-retry.py "$@"; }

release_inventory() {
  retry_read gh api "repos/$repo/releases?per_page=100" --paginate --slurp
}

release_manifest() {
  release_inventory | jq -c --arg tag "$tag" \
    'map(.[] | select(.tag_name == $tag)) | sort_by(.draft) | .[0] // empty'
}

download_feed() {
  local destination=$1
  retry_read --allow-http-404 curl -fsSL --connect-timeout 8 --max-time 20 -H 'Cache-Control: no-cache' \
    -o "$destination" -w '%{http_code}' "$feed?release=$RANDOM$RANDOM"
}

read_feed() {
  local destination=$1 http
  http=$(download_feed "$destination")
  case "$http" in
    200) ;;
    404) rm -f "$destination"; [[ $tag == v1.0.0 ]] || die "Only v1.0.0 can initialize the feed" ;;
    *) die "Appcast returned HTTP $http" ;;
  esac
}

next_build() {
  local current=$1 highest=1
  if [[ -f $current ]]; then highest=$(python3 -I Scripts/release-metadata.py build "$current"); fi
  echo "$((highest + 1))"
}

release_tag_build() {
  local build
  [[ $(git cat-file -t "refs/tags/$tag") == tag ]] || die "$tag must be annotated"
  build=$(git for-each-ref --format='%(contents:trailers:key=Build,valueonly)' "refs/tags/$tag")
  [[ $build =~ ^[1-9][0-9]*$ ]] || die "$tag needs one numeric Build trailer"
  printf '%s\n' "$build"
}

require_origin() {
  case "$(git remote get-url origin)" in
    "https://github.com/$repo"|"https://github.com/$repo.git"|"git@github.com:$repo.git") ;;
    *) die "Expected $repo as origin" ;;
  esac
}

codesign_with_timestamp() {
  local retries=0 status output
  while :; do
    status=0
    output=$(codesign --timestamp "$@" 2>&1) || status=$?
    if [[ -n $output ]]; then printf '%s\n' "$output" >&2; fi
    if (( status == 0 )); then return 0; fi
    if (( retries == 3 )) || [[ $output != *"timestamp service is not available"* ]]; then
      return "$status"
    fi
    retries=$((retries + 1))
    echo "Retrying Apple timestamp (retry $retries of 3, in ${retries}s)" >&2
    sleep "$retries"
  done
}

hdiutil_create_with_retry() {
  local retries=0 status output
  while :; do
    status=0
    output=$(hdiutil create "$@" 2>&1) || status=$?
    if [[ -n $output ]]; then printf '%s\n' "$output" >&2; fi
    if (( status == 0 )); then return 0; fi
    if (( retries == 3 )) || [[ $output != *"Resource busy"* ]]; then
      return "$status"
    fi
    retries=$((retries + 1))
    echo "Retrying disk image creation after a busy resource (retry $retries of 3, in $((retries * 5))s)" >&2
    sleep "$((retries * 5))"
  done
}

use_openssl() {
  if [[ -z ${OPENSSL:-} ]] && command -v brew >/dev/null; then
    OPENSSL="$(brew --prefix openssl@3)/bin/openssl"
  fi
  export OPENSSL="${OPENSSL:-openssl}"
  [[ $("$OPENSSL" version) == OpenSSL\ [3-9].* ]] || die "OpenSSL 3 or newer is required"
}

require_tools() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null || die "$tool is not installed"
  done
}
