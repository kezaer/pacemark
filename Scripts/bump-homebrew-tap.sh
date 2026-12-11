#!/usr/bin/env bash
set -euo pipefail
caller=$PWD
cd "$(dirname "$0")/.."
source Scripts/release-common.sh
tag=${1:-}
tap=${2:?Usage: bump-homebrew-tap.sh vX.Y.Z path-to-tap [--verified PUBLIC_ASSETS]}
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid tap release tag"
case "$tap" in /*) ;; *) tap="$caller/$tap" ;; esac
tap_credentials=(-c credential.helper= -c 'credential.helper=!gh auth git-credential')
git_tap() { git -C "$tap" "${tap_credentials[@]}" "$@"; }

head=$(git rev-parse HEAD)
if [[ $# == 4 && $3 == --verified ]]; then
  public=$4
  [[ $public == "$PWD/.xcode-derived/release/$tag/$head/public" ]] || die "Unexpected verified assets path"
  if [[ ! -d $tap ]]; then
    retry_read git "${tap_credentials[@]}" \
      clone --quiet --branch main --single-branch https://github.com/kezaer/homebrew-tap.git "$tap"
  fi
elif [[ $# == 2 ]]; then
  Scripts/release.sh promote "$tag"
  public="$PWD/.xcode-derived/release/$tag/$head/public"
else
  die "Usage: bump-homebrew-tap.sh vX.Y.Z path-to-tap [--verified PUBLIC_ASSETS]"
fi
case "$(git_tap remote get-url origin)" in
  https://github.com/kezaer/homebrew-tap[.]git|https://github.com/kezaer/homebrew-tap|git@github.com:kezaer/homebrew-tap.git) ;;
  *) die "Wrong tap origin" ;;
esac
cmp "$public/appcast.xml" dist/pages/appcast.xml || die "The appcast differs from locally verified promotion"
version=${tag#v}
name="Pacemark-$version.dmg"
(cd "$public" && shasum -a 256 -c "$name.sha256")
sha=$(shasum -a 256 "$public/$name" | awk '{print $1}')
candidate=$(mktemp)
trap 'rm -f "$candidate"' EXIT
sed -e "s/@VERSION@/$version/" -e "s/@SHA256@/$sha/" packaging/homebrew/pacemark.rb > "$candidate"
cask=Casks/pacemark.rb
ensure_newer() {
    local old
    old=$(sed -nE 's/^  version "([0-9.]+)"$/\1/p' <<<"$1")
    python3 - "$old" "$version" <<'PY'
import re, sys
old, new = sys.argv[1:]
if not re.fullmatch(r"\d+\.\d+\.\d+", old):
    sys.exit(f"Unexpected current Homebrew version: {old!r}")
if tuple(map(int, old.split("."))) >= tuple(map(int, new.split("."))):
    sys.exit("Refusing to replace an equal or newer version of the Homebrew cask")
PY
}

dirty=$(git_tap status --porcelain --untracked-files=all)
if [[ -n $dirty ]]; then
  case "$dirty" in
    " M $cask"|"M  $cask"|"A  $cask"|"?? $cask") ;;
    *) die "Tap checkout has unrelated edits. Preserve them in a separate checkout and retry." ;;
  esac
  cmp -s "$candidate" "$tap/$cask" || die "Dirty cask differs from the release candidate"
  if old_cask=$(git_tap show "HEAD:$cask" 2>/dev/null); then ensure_newer "$old_cask"; fi
  git_tap add "$cask"
  git_tap commit -m "Update Pacemark to $version" -- "$cask"
fi
for attempt in 1 2 3; do
  retry_read git -C "$tap" "${tap_credentials[@]}" fetch --quiet origin main
  if ! git_tap rebase --quiet FETCH_HEAD; then
    git_tap rebase --abort 2>/dev/null || true
    die "Tap rebase failed, check $tap"
  fi
  if [[ -f $tap/$cask ]] && ! cmp -s "$candidate" "$tap/$cask"; then
    ensure_newer "$(cat "$tap/$cask")"
  fi
  if ! cmp -s "$candidate" "$tap/$cask"; then
    mkdir -p "$tap/Casks"
    cp "$candidate" "$tap/$cask"
    git_tap add "$cask"
    git_tap commit -m "Update Pacemark to $version" -- "$cask"
  fi
  if git_tap push origin HEAD:refs/heads/main; then exit 0; fi
  echo "Tap push failed (attempt $attempt). Rebasing before retry."
  sleep "$attempt"
done
die "Couldn't push the tap"
