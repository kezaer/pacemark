#!/usr/bin/env bash
set -Eeuo pipefail
caller=$PWD
cd "$(dirname "$0")/.."
root=$PWD
source Scripts/release-common.sh

version= notes= candidate=false install=true supersede=false
while (($#)); do
  case "$1" in
    --notes)
      [[ $# -ge 2 ]] || die "--notes needs a readable file"
      case "$2" in /*) notes=$2 ;; *) notes=$caller/$2 ;; esac
      [[ -f $notes && -r $notes ]] || die "--notes needs a readable file"
      shift 2 ;;
    --candidate) candidate=true; shift ;;
    --no-install) install=false; shift ;;
    --supersede) supersede=true; shift ;;
    -h|--help) echo 'Usage: Scripts/release-cut.sh X.Y.Z [--notes FILE] [--candidate] [--no-install] [--supersede]'; exit 0 ;;
    -*) die "Unknown option $1" ;;
    *) [[ -z $version ]] || die "Unexpected argument $1"; version=$1; shift ;;
  esac
done
[[ $version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die "Expected X.Y.Z (see --help)"
if $candidate && $supersede; then die "--supersede is for production releases"; fi
tag=v$version
require_tools python3 git gh jq curl caffeinate
require_origin

# One cut on the signing Mac, including independent clones.
if [[ ${PACEMARK_CUT_LOCKED:-} != "$root" || ! -e /dev/fd/8 ]]; then
  exec python3 - "$root/Scripts/release-cut.sh" "$version" "$notes" "$candidate" "$install" "$supersede" <<'PY'
import fcntl, os, sys
from pathlib import Path

script, version, notes, candidate, install, supersede = sys.argv[1:]
cache = Path.home() / "Library/Caches/pacemark-release"
cache.mkdir(parents=True, exist_ok=True)
fd = os.open(cache / "lock", os.O_CREAT | os.O_RDWR, 0o600)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit("Another Pacemark release cut is running")
if fd != 8:
    os.dup2(fd, 8, inheritable=True)
    os.close(fd)
else:
    os.set_inheritable(fd, True)
args = [script, version]
if notes:
    args += ["--notes", notes]
if candidate == "true":
    args += ["--candidate"]
if install == "false":
    args += ["--no-install"]
if supersede == "true":
    args += ["--supersede"]
os.environ["PACEMARK_CUT_LOCKED"] = os.path.dirname(os.path.dirname(script))
os.execv(script, args)
PY
fi

work="$root/.build/release-cut/$tag"
checkout="$root/.build/release-cut/source"
source_sha=$(git rev-parse HEAD)
if $candidate; then
  work="$work/candidates/$source_sha"
  checkout=$root
fi
mkdir -p "$work"
run=$(mktemp -d "$work/run.XXXXXX")
exec > >(tee -a "$run/release.log" 8<&-) 2>&1
start=$SECONDS
workers=""
caffeinate -dimsu -w $$ 8<&- &
caffeinate_pid=$!

finish() {
  local result=$? duration stage seconds status
  trap - EXIT
  trap '' HUP INT TERM
  if [[ -n $workers ]]; then
    for pid in $workers; do kill -TERM -- "-$pid" 2>/dev/null || true; done
    local deadline=$((SECONDS + 5))
    for pid in $workers; do
      while kill -0 "$pid" 2>/dev/null && (( SECONDS < deadline )); do sleep 0.2; done
      kill -KILL -- "-$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    done
  fi
  kill "$caffeinate_pid" 2>/dev/null || true
  duration=$((SECONDS - start))
  printf '\n%-18s %8s %s\n' Stage Elapsed Result
  for stage in preflight tag package smoke publish verify feed tap install; do
    if [[ -f $run/$stage.result ]]; then
      read -r seconds status < "$run/$stage.result"
      if [[ $status == 0 ]]; then status=passed; else status="failed ($status)"; fi
      printf '%-18s %7ss %s\n' "$stage" "$seconds" "$status"
    fi
  done
  printf '%-18s %7ss\nLog %s\n' Total "$duration" "$run/release.log"
  if (( duration > 600 )); then echo "Warning: release exceeded 10 minutes"; fi
  if (( result != 0 )); then echo "Release stopped (exit $result). Rerun the same command to resume."; fi
  exit "$result"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

start_stage() {
  local label=$1
  shift
  # Only stage workers need their own group for cancellation.
  set -m
  (
    set +m
    trap - EXIT
    began=$SECONDS
    trap 'status=$?; printf "%s %s\n" "$((SECONDS - began))" "$status" > "$run/$label.result"; if ((status)); then echo "$label failed (exit $status)"; fi' EXIT
    trap 'exit 143' TERM
    echo "== $label"
    "$@"
  ) &
  stage_pid=$!
  set +m
  workers="$workers $stage_pid"
}

await_stage() {
  local label=$1 pid=$2 timeout=$3 began=$SECONDS next=$((SECONDS + 15)) result=0
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS >= next )); then
      echo "$label still running ($((SECONDS - began))s)"
      next=$((SECONDS + 15))
    fi
    if (( SECONDS - began >= timeout )); then
      echo "$label timed out after ${timeout}s"
      return 124
    fi
    sleep 1
  done
  wait "$pid" || result=$?
  workers=${workers/ $pid/}
  return "$result"
}

in_checkout() { (cd "$checkout" && "$@"); }

new_notes() {
  if [[ -n $notes ]]; then cp "$notes" "$1"; return; fi
  local range=$sha previous
  if [[ -f $run/live.xml ]]; then
    previous=$(python3 -I Scripts/release-metadata.py previous-tag "$run/live.xml")
    retry_read git fetch --quiet --no-tags origin "refs/tags/$previous"
    git merge-base --is-ancestor "FETCH_HEAD^{commit}" "$sha" \
      || die "$previous is outside the release history"
    range="FETCH_HEAD..$sha"
  fi
  git log --first-parent --format='%s%x1f%b%x1e' "$range" | python3 -c '
import re, sys
lines = []
for record in sys.stdin.read().split("\x1e"):
    subject, _, body = record.strip().partition("\x1f")
    merge = re.match(r"Merge pull request #(\d+) from ", subject)
    if merge and body.strip():
        lines.append(f"- {body.strip().splitlines()[0]} (#{merge[1]})")
    elif re.search(r" \(#\d+\)$", subject):
        lines.append(f"- {subject}")
print("\n".join(lines) or "- No merged pull requests since the previous release.")
' > "$1"
}

preflight() {
  local sha build remote local_tag response bar previous published main plan
  retry_read --quiet gh auth status >/dev/null || die "Check GitHub connectivity and gh auth login"
  remote=$(retry_read git ls-remote --tags origin "refs/tags/$tag" "refs/tags/$tag^{}")
  local_tag=$(git show-ref --verify --hash "refs/tags/$tag" 2>/dev/null || true)
  if $candidate || [[ ! -d $work/plan ]]; then
    [[ -z $remote && -z $local_tag ]] || die "Tag $tag already exists"
  fi
  published=false
  if ! $candidate && [[ -n $remote ]] && release_public; then published=true; fi
  if $candidate; then
    sha=$source_sha
    [[ -z $(git status --porcelain) ]] || die "Use a clean checkout for the candidate"
  else
    retry_read git fetch --quiet --no-tags origin +refs/heads/main:refs/remotes/origin/main
    main=$(git rev-parse origin/main)
    if [[ -d $work/plan && -z $remote && -z $local_tag && $(cat "$work/plan/sha") != "$main" ]]; then
      mv "$work/plan" "$run/untagged-plan"
    fi
    if [[ -d $work/plan ]]; then
      sha=$(cat "$work/plan/sha")
      git merge-base --is-ancestor "$sha" origin/main || die "Saved release commit is outside main"
    else
      sha=$main
    fi
    retry_read gh api "repos/$repo/rulesets/29174943" > "$run/ruleset.json"
    retry_read gh api "repos/$repo/commits/$sha/status" --paginate --slurp > "$run/statuses.json"
    retry_read gh api "repos/$repo/commits/$sha/check-runs?per_page=100&filter=all" --paginate --slurp > "$run/checks.json"
    python3 -I -B Scripts/release-metadata.py checks "$run/ruleset.json" "$run/statuses.json" "$run/checks.json"
    if [[ -n $remote ]]; then
      [[ $(awk '/\^\{\}$/ {print $1}' <<<"$remote") == "$sha" ]] || die "Remote $tag differs from the saved release commit"
    fi
    if [[ -n $local_tag ]]; then
      [[ $(git cat-file -t "$local_tag") == tag && $(git rev-parse "refs/tags/$tag^{commit}") == "$sha" ]] \
        || die "Local $tag differs from the saved annotated tag"
    fi
    retry_read gh api repos/kezaer/homebrew-tap --jq '.permissions.push' | grep -Fx true >/dev/null \
      || die "GitHub account cannot push to the Homebrew tap"
    if $install || ! $published; then
      [[ -w /Applications ]] || die "The release requires writable /Applications"
    fi
    if [[ ! -d $checkout ]]; then
      git worktree add --quiet --detach "$checkout" "$sha"
    else
      [[ -z $(git -C "$checkout" status --porcelain) ]] || die "Release checkout has local edits: $checkout"
      git -C "$checkout" switch --quiet --detach "$sha"
    fi
    if [[ $(in_checkout Scripts/release.sh protocol 2>/dev/null) != commit-scoped-v1 ]]; then
      if $published; then
        die "Release commit $sha predates commit-scoped package verification. Preserve published $tag and use a higher version."
      fi
      die "Release commit $sha predates commit-scoped package verification. Delete the unpublished local/remote tag $tag, $work, and $checkout/dist/$tag, then rerun from current main."
    fi
  fi
  if [[ ! -d $work/plan ]] || { ! $candidate && [[ -z $remote ]]; }; then
    read_feed "$run/live.xml"
    build=$(next_build "$run/live.xml")
    if ! $candidate; then
      retry_read git fetch --quiet --tags origin
      release_inventory > "$run/releases.json"
      response=$(python3 -I Scripts/release-metadata.py highest-build "$repo" "$run/releases.json" "$tag" \
        "$run/live.xml" "$root/.build/release-cut/appcasts")
      if (( response >= build )); then build=$((response + 1)); fi
      if [[ -n $local_tag ]]; then
        [[ $(cat "$work/plan/build") == "$build" ]] \
          || die "Unpushed $tag reserves a stale build. Remove that local tag and rerun."
      fi
      if [[ -f $run/live.xml ]]; then
        previous=$(python3 -I Scripts/release-metadata.py previous-tag "$run/live.xml")
        python3 -I Scripts/release-metadata.py newer-version "${previous#v}" "$version"
        response=$(retry_read gh api "repos/$repo/releases/latest" --jq .tag_name)
        if [[ $response != "$previous" ]]; then
          $supersede || die "GitHub latest is $response while the feed is $previous. Finish promotion or use --supersede with a higher version."
          python3 -I Scripts/release-metadata.py newer-version "${previous#v}" "${response#v}"
          python3 -I Scripts/release-metadata.py newer-version "${response#v}" "$version"
        fi
      fi
    fi
  fi
  if [[ ! -d $work/plan ]]; then
    plan=$(mktemp -d "$work/plan.XXXXXX")
    printf '%s\n' "$sha" > "$plan/sha"
    printf '%s\n' "$build" > "$plan/build"
    new_notes "$plan/notes.md"
    [[ -s $plan/notes.md ]] || die "Release notes are empty"
    mv "$plan" "$work/plan"
  else
    if [[ -n $notes ]]; then
      cmp "$notes" "$work/plan/notes.md" || die "--notes differs from the saved release notes"
    fi
    if ! $candidate && [[ -z $remote && -z $local_tag ]]; then
      printf '%s\n' "$build" > "$work/plan/build.tmp"
      mv "$work/plan/build.tmp" "$work/plan/build"
    fi
  fi
  if ! $candidate && ! $published; then
    [[ $(stat -f '%Su' /dev/console) == "$(id -un)" ]] || die "Live smoke needs the logged-in macOS console session"
    bar=$(command -v enclosure-bar || echo /Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar)
    "$bar" ctl status | jq -e '.permissions.accessibility == true and .active_session == null' >/dev/null \
      || die "Enclosure Bar needs Accessibility and an idle session"
    response=$("$bar" ctl --help)
    jq -e 'any(.commands[]; .name == "end_test_session" and .inputSchema.properties.session_id != null)' <<<"$response" >/dev/null \
      || die "Enclosure Bar is missing session-ID cleanup"
    jq -e 'any(.commands[]; .name == "click_item" and .inputSchema.properties.bundle_id != null)' <<<"$response" >/dev/null \
      || die "Live smoke needs Enclosure Bar 1.3.7 or later (click_item by bundle ID); update Enclosure Bar"
  fi
  echo "Pacemark $version ($(cat "$work/plan/build")) at $sha"
  if ! $published; then in_checkout Scripts/release.sh preflight "$tag"; fi
}

push_tag() {
  local remote
  remote=$(retry_read git ls-remote --refs origin "refs/tags/$tag" | cut -f1)
  if ! git show-ref --verify --quiet "refs/tags/$tag"; then
    if [[ -n $remote ]]; then
      retry_read git fetch --quiet origin "refs/tags/$tag:refs/tags/$tag"
    else
      [[ $(retry_read git ls-remote --heads origin refs/heads/main | cut -f1) == "$sha" ]] \
        || die "Main advanced during preflight. Rerun to plan from the new tip."
      git tag --annotate --no-sign "$tag" "$sha" -m "Pacemark $version" -m "Build: $build"
    fi
  fi
  [[ $(git cat-file -t "refs/tags/$tag") == tag && $(git rev-parse "refs/tags/$tag^{commit}") == "$sha" ]] \
    || die "Tag $tag is not the annotated release commit"
  [[ $(release_tag_build) == "$build" ]] || die "Tag $tag build differs from the saved plan"
  if [[ -z $remote ]]; then git push origin "refs/tags/$tag"; else
    [[ $remote == "$(git rev-parse "refs/tags/$tag")" ]] || die "Tag differs from origin"
  fi
}

release_public() {
  local manifest
  manifest=$(release_manifest) || die "Couldn't check the GitHub release for $tag"
  [[ -n $manifest ]] && jq -e '.draft == false' <<<"$manifest" >/dev/null
}

feed_matches() {
  [[ $1 == 200 ]] && cmp -s "$checkout/dist/pages/appcast.xml" "$run/deployed.xml"
}

deploy_feed() {
  local workflow_run dispatch status appcast_sha code
  code=$(download_feed "$run/deployed.xml")
  [[ $code == 200 || $code == 404 ]] || die "Appcast returned HTTP $code"
  if feed_matches "$code"; then echo "Appcast already serves $tag"; return; fi
  workflow_run=$(retry_read gh run list -R "$repo" -w release.yml -b main -e workflow_dispatch -L 30 \
    --json databaseId,displayTitle,status,conclusion \
    --jq "map(select(.displayTitle == \"Promote $tag\" and (.status != \"completed\" or .conclusion == \"success\"))) | .[0].databaseId // empty")
  if [[ -z $workflow_run ]]; then
    appcast_sha=$(shasum -a 256 "$checkout/dist/pages/appcast.xml" | awk '{print $1}')
    dispatch=$(gh workflow run release.yml -R "$repo" --ref main -f promote_tag="$tag" \
      -f verified_locally=true -f appcast_sha256="$appcast_sha")
    if [[ $dispatch =~ /actions/runs/([0-9]+) ]]; then workflow_run=${BASH_REMATCH[1]}; fi
    for attempt in {1..12}; do
      [[ -z $workflow_run ]] || break
      sleep 2
      workflow_run=$(retry_read gh run list -R "$repo" -w release.yml -b main -e workflow_dispatch -L 30 \
        --json databaseId,displayTitle --jq "map(select(.displayTitle == \"Promote $tag\")) | .[0].databaseId // empty")
    done
    [[ -n $workflow_run ]] || die "Pages workflow did not appear for $tag"
  fi
  echo "Pages https://github.com/$repo/actions/runs/$workflow_run"
  while :; do
    status=$(retry_read gh run view "$workflow_run" -R "$repo" --json status,conclusion --jq '.status + " " + .conclusion')
    case "$status" in
      'completed success') break ;;
      'completed '*) die "Pages workflow $workflow_run finished with ${status#completed }" ;;
    esac
    sleep 5
  done
  for attempt in {1..15}; do
    if code=$(download_feed "$run/deployed.xml") && feed_matches "$code"; then
      echo "Appcast now serves $tag"
      return
    fi
    sleep 3
  done
  die "Pages completed but the live appcast still differs"
}

verify_installed() {
  local app=$1 info="$1/Contents/Info.plist" assessment
  [[ -d $app && $(plutil -extract CFBundleShortVersionString raw "$info") == "$version" &&
    $(plutil -extract CFBundleVersion raw "$info") == "$build" &&
    $(plutil -extract PacemarkSourceRevision raw "$info" 2>/dev/null) == "$sha" ]] || return 1
  codesign --verify --deep --strict \
    -R '=anchor apple generic and identifier "com.kezaer.pacemark" and certificate leaf[subject.OU] = "46DQYGR8QP"' "$app" || return 1
  xcrun stapler validate "$app" || return 1
  assessment=$(spctl -a -t exec -vv "$app" 2>&1) || { echo "$assessment" >&2; return 1; }
  grep -Fx 'source=Notarized Developer ID' <<<"$assessment"
}

install_release() (
  source "$checkout/Scripts/pacemark.sh"
  target=/Applications/Pacemark.app
  if ! verify_installed "$target"; then
    mount=$(mktemp -d)
    trap 'hdiutil detach "$mount" >/dev/null 2>&1 || true; rmdir "$mount"' EXIT
    hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$public/Pacemark-$version.dmg"
    install_pacemark "$mount/Pacemark.app" "$target" "$HOME/Library/Application Support/Pacemark/Backups" \
      "$HOME/Library/Caches" com.kezaer.pacemark
    verify_installed "$target" || die "Installed bundle failed notarization or version verification"
  fi
  open "$target"
  echo "Installed Pacemark $version ($build)"
)

start_stage preflight preflight
await_stage preflight "$stage_pid" 140
sha=$(cat "$work/plan/sha")
build=$(cat "$work/plan/build")
release_dir="$checkout/.xcode-derived/release/$tag/$sha"
package_flags=()
if $candidate; then
  release_dir="$checkout/.xcode-derived/release/candidates/$tag/$sha"
  package_flags=(--candidate)
else
  start_stage tag push_tag
  await_stage tag "$stage_pid" 45
fi

if $candidate || ! release_public; then
  report="$checkout/.build/live-smoke/$sha/report.json"
  start_stage package in_checkout Scripts/release.sh package "$tag" ${package_flags[@]+"${package_flags[@]}"} \
    --build "$build" --notes "$work/plan/notes.md"
  packaging=$stage_pid
  smoke=''
  smoke_bundle="$release_dir/unsigned/Pacemark.app"
  if [[ ! -f $report ]] || ! python3 -I Scripts/qa/live-smoke.py --verify "$report" "$sha" "$version" "$build"; then
    start_stage smoke in_checkout Scripts/qa/live-smoke.sh --product "$smoke_bundle" "$build"
    smoke=$stage_pid
  fi
  await_stage package "$packaging" 540
  if [[ -n $smoke ]]; then
    [[ -d $smoke_bundle ]] || die "Live smoke cannot run: packaging finished without producing $smoke_bundle"
    await_stage smoke "$smoke" 90
  fi
  if $candidate; then
    echo "Candidate packaged and smoke passed: $checkout/dist/candidates/$tag/$sha"
    exit 0
  fi
  start_stage publish in_checkout Scripts/release.sh publish "$tag" --build "$build"
  await_stage publish "$stage_pid" 120
fi

public="$release_dir/public"
start_stage verify in_checkout Scripts/release.sh promote "$tag" --build "$build"
await_stage verify "$stage_pid" 90
start_stage feed deploy_feed
deploy=$stage_pid
start_stage tap in_checkout Scripts/bump-homebrew-tap.sh "$tag" "$work/tap" --verified "$public"
tap=$stage_pid
await_stage feed "$deploy" 200
await_stage tap "$tap" 90
if $install; then
  start_stage install install_release
  await_stage install "$stage_pid" 120
fi
echo "Released Pacemark $version ($build) at https://github.com/$repo/releases/tag/$tag"
