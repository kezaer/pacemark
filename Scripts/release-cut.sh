#!/usr/bin/env bash
# Cut a Pacemark release end to end: version bump PR → green CI → auto-merge → live smoke
# on the merge commit → tag → sign, notarize and publish → promote, Pages and Homebrew on
# GitHub → verify the live feed → install the notarized DMG into /Applications.
#
#   Scripts/release-cut.sh 1.5.13 --notes path/to/notes.md [--ci gh|local] [--no-install]
#
# Each stage checks whether it already happened (PR merged, tag pushed, release published,
# feed promoted), so rerunning after a failure resumes where it stopped.
#
# Signing stays on this Mac: GitHub has no Developer ID, notary or Sparkle secrets, so the
# release workflow only promotes, deploys and updates the tap. See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
repo=kezaer/pacemark
feed=https://kezaer.github.io/pacemark/appcast.xml
die() { echo "release-cut: $*" >&2; exit 1; }
say() { printf '\n== %s\n' "$*"; }

version= notes= ci=gh install=true
while (($#)); do
  case $1 in
    --notes) notes=${2:?}; shift 2 ;;
    --ci) ci=${2:?}; shift 2 ;;
    --no-install) install=false; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) [[ -z $version ]] || die "unexpected argument: $1"; version=$1; shift ;;
  esac
done
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: release-cut.sh X.Y.Z --notes FILE [--ci gh|local] [--no-install]"
[[ $ci == gh || $ci == local ]] || die "--ci is gh or local"
tag=v$version
branch=release-$version
work=$root/.build/release-cut/$tag
mkdir -p "$work"
for tool in gh jq git xcodegen; do command -v "$tool" >/dev/null || die "$tool is not installed"; done
gh auth status >/dev/null 2>&1 || die "gh is not signed in"

# GitHub's API drops connections now and then; retry read-only calls.
retry() { local n; for n in 1 2 3 4 5; do "$@" && return 0; sleep $((n * 10)); done; return 1; }

# The live smoke and screen QA need an unlocked screen; keep the display awake meanwhile.
caffeinate -dimsu -w $$ &

git fetch --quiet origin main --tags

# 1. Version bump and notes, through a PR that merges itself once CI passes.
pr=$(retry gh pr list --repo $repo --head "$branch" --state all --json number,state \
  --jq 'map(select(.state != "CLOSED")) | .[0].number // empty')
if [[ -z $pr ]]; then
  say "Bump to $version"
  [[ -n $notes && -f $notes ]] || die "--notes must name the release notes file"
  git ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null && die "$tag already exists"
  bump=$work/bump
  rm -rf "$bump"; git worktree prune
  git worktree add --quiet -B "$branch" "$bump" origin/main
  current=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: \([0-9][0-9]*\)$/\1/p' "$bump/project.yml")
  [[ $current =~ ^[0-9]+$ ]] || die "couldn't read CURRENT_PROJECT_VERSION from project.yml"
  build=$((current + 1))
  sed -i '' -E "s/^( *MARKETING_VERSION: )\"[0-9.]+\"$/\1\"$version\"/; s/^( *CURRENT_PROJECT_VERSION: )[0-9]+$/\1$build/" "$bump/project.yml"
  (cd "$bump" && xcodegen generate --quiet)
  cp "$notes" "$bump/docs/release-notes/$tag.md"
  grep -q "MARKETING_VERSION = $version;" "$bump/Pacemark.xcodeproj/project.pbxproj" || die "xcodegen didn't apply $version"
  git -C "$bump" add -A
  git -C "$bump" commit --quiet -m "Pacemark $version"
  git -C "$bump" push --quiet -u origin "$branch"
  pr=$(cd "$bump" && gh pr create --repo $repo --base main --head "$branch" --title "Pacemark $version" \
    --body "Version $version (build $build) and its release notes. Opened by Scripts/release-cut.sh." \
    | sed -n 's#.*/pull/\([0-9][0-9]*\).*#\1#p')
  [[ -n $pr ]] || die "couldn't open the release PR"
  git worktree remove --force "$bump"
fi
echo "Release PR #$pr"

state=$(retry gh pr view "$pr" --repo $repo --json state --jq .state)
if [[ $state == OPEN ]]; then
  retry gh pr merge "$pr" --repo $repo --auto --merge >/dev/null
  if [[ $ci == local ]]; then
    say "CI through Xiabo"
    Scripts/ci.sh local --pr "$pr" --timeout 7000
  fi
  say "Waiting for CI and auto-merge of #$pr"
  # `ci.sh status` reads the latest report per job from either source, so a hosted run
  # cancelled for a local one (or for want of a runner) doesn't count as a failure.
  deadline=$((SECONDS + 3 * 3600)) ready_since=
  while :; do
    state=$(retry gh pr view "$pr" --repo $repo --json state --jq .state)
    [[ $state == MERGED ]] && break
    [[ $state == CLOSED ]] && die "#$pr was closed"
    status=$(Scripts/ci.sh status --pr "$pr" 2>/dev/null || true)
    if grep -Eq '^  [^:]+: (failure|error) ' <<<"$status"; then
      grep -E '^  [^:]+: (failure|error) ' <<<"$status" >&2
      die "CI failed on #$pr — fix it, or rerun the jobs (Scripts/ci.sh local --pr $pr), then rerun this"
    fi
    if grep -q 'Ready to merge on CI: yes' <<<"$status"; then
      ready_since=${ready_since:-$SECONDS}
      ((SECONDS - ready_since < 900)) || die "#$pr is green but auto-merge hasn't merged it in 15 minutes"
    fi
    ((SECONDS < deadline)) || die "#$pr hasn't merged after 3 hours"
    sleep 60
  done
fi
sha=$(retry gh pr view "$pr" --repo $repo --json mergeCommit --jq .mergeCommit.oid)
[[ $sha =~ ^[0-9a-f]{40}$ ]] || die "couldn't read the merge commit of #$pr"
echo "Release commit $sha"

# 2. A clean checkout of the release commit for the live smoke and packaging.
git fetch --quiet origin main --tags
checkout=$work/checkout
if [[ ! -d $checkout ]]; then
  git worktree prune
  git worktree add --quiet --detach "$checkout" "$sha"
fi
[[ $(git -C "$checkout" rev-parse HEAD) == "$sha" ]] || die "$checkout isn't at $sha"
report=$checkout/.build/live-smoke/$sha/report.json

if ! git ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null; then
  if [[ ! -f $report ]]; then
    say "Live smoke on $sha (keep the screen awake and leave the pointer alone)"
    (cd "$checkout" && Scripts/qa/live-smoke.sh)
  fi
  [[ -f $report ]] || die "live smoke wrote no report"
  say "Tag $tag"
  git -C "$checkout" tag -a "$tag" -m "Pacemark $version" "$sha"
  git -C "$checkout" push --quiet origin "refs/tags/$tag"
fi
git -C "$checkout" fetch --quiet origin "refs/tags/$tag:refs/tags/$tag" 2>/dev/null || true
[[ $(git -C "$checkout" rev-parse "refs/tags/$tag^{commit}") == "$sha" ]] || die "$tag doesn't point at $sha"
git -C "$checkout" checkout --quiet --detach "refs/tags/$tag"

# 3. Sign, notarize and publish on this Mac.
published=$(retry gh release view "$tag" --repo $repo --json isDraft --jq '.isDraft | not' 2>/dev/null || echo false)
if [[ $published != true ]]; then
  say "Package, notarize and publish $tag"
  if [[ -z ${OPENSSL:-} ]] && command -v brew >/dev/null; then
    export OPENSSL="$(brew --prefix openssl@3)/bin/openssl"
  fi
  (cd "$checkout" && Scripts/release.sh package "$tag" && Scripts/release.sh publish "$tag")
fi

# 4. Promote, deploy the feed and update Homebrew on GitHub. When no macOS runner takes the
#    promote job, verify on this Mac and promote on Linux instead, then bump the tap here.
build=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: \([0-9][0-9]*\)$/\1/p' "$checkout/project.yml")
promoted() { curl -fsSL "$feed?cut=$RANDOM" 2>/dev/null | grep -q "sparkle:version>$build<"; }
dispatch() {
  local before id
  before=$(retry gh run list --repo $repo --workflow release.yml --limit 1 --json databaseId --jq '.[0].databaseId // 0')
  # Newer gh prints the run's URL; keep it out of the id this function returns.
  retry gh workflow run release.yml --repo $repo --ref main "$@" >&2
  for _ in $(seq 30); do
    id=$(gh run list --repo $repo --workflow release.yml --limit 1 --json databaseId --jq '.[0].databaseId // 0' 2>/dev/null || echo 0)
    [[ $id != "$before" && $id != 0 ]] && { echo "$id"; return 0; }
    sleep 5
  done
  die "the release workflow run didn't appear"
}
if ! promoted; then
  say "Promote $tag on GitHub"
  run=$(dispatch -f promote_tag="$tag")
  echo "https://github.com/$repo/actions/runs/$run"
  # Give a macOS runner 15 minutes to pick up promotion before switching to the Linux path.
  waited=0
  [[ $run =~ ^[0-9]+$ ]] || die "couldn't read the release workflow run id: $run"
  while [[ $(retry gh run view "$run" --repo $repo --json jobs --jq '[.jobs[] | select(.name | startswith("promote")) | .status] | first // "queued"' || echo queued) == queued ]]; do
    if ((waited >= 900)); then
      say "No macOS runner for promotion; verifying here and promoting on Linux"
      gh run cancel "$run" --repo $repo >/dev/null 2>&1 || true
      (cd "$checkout" && Scripts/release.sh promote "$tag")
      run=$(dispatch -f promote_tag="$tag" -f verified_locally=true)
      local_tap=true
      break
    fi
    sleep 30; waited=$((waited + 30))
  done
  gh run watch "$run" --repo $repo --exit-status >/dev/null || die "release workflow run $run failed"
  if [[ ${local_tap:-} == true ]]; then
    (cd "$checkout" && Scripts/bump-homebrew-tap.sh "$tag" "$(brew --repository kezaer/tap)")
  fi
fi
for _ in $(seq 20); do promoted && break; sleep 30; done
promoted || die "the feed doesn't offer build $build yet"
echo "Feed offers $version ($build)"

# 5. Install the published, notarized DMG.
if $install; then
  say "Install $tag"
  dl=$work/download
  rm -rf "$dl"; mkdir -p "$dl"
  retry gh release download "$tag" --repo $repo --dir "$dl" --pattern "Pacemark-$version.dmg" --pattern "Pacemark-$version.dmg.sha256"
  (cd "$dl" && shasum -a 256 -c "Pacemark-$version.dmg.sha256")
  spctl -a -t open --context context:primary-signature -vv "$dl/Pacemark-$version.dmg" 2>&1 \
    | grep -Fx 'source=Notarized Developer ID' >/dev/null || die "the DMG isn't notarized"
  mount=$(hdiutil attach -nobrowse -readonly "$dl/Pacemark-$version.dmg" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')
  trap 'hdiutil detach -quiet "$mount" 2>/dev/null || true' EXIT
  osascript -e 'tell application id "com.kezaer.pacemark" to quit' 2>/dev/null || true
  for _ in $(seq 20); do pgrep -xq Pacemark || break; sleep 0.5; done
  ditto "$mount/Pacemark.app" /Applications/Pacemark.app.new
  rm -rf /Applications/Pacemark.app
  mv /Applications/Pacemark.app.new /Applications/Pacemark.app
  spctl -a -vv /Applications/Pacemark.app 2>&1 | grep -Fx 'source=Notarized Developer ID' >/dev/null \
    || die "the installed app failed Gatekeeper"
  installed=$(defaults read /Applications/Pacemark.app/Contents/Info CFBundleShortVersionString)
  [[ $installed == "$version" ]] || die "installed $installed, expected $version"
  open -a /Applications/Pacemark.app
  echo "Installed Pacemark $version ($build)"
fi

say "Pacemark $version is released: https://github.com/$repo/releases/tag/$tag"
