#!/usr/bin/env python3
"""Run Pacemark's CI on GitHub or locally through Xiabo, with one result on the PR.

.github/workflows/ci.yml is the only definition of the jobs. Scripts/ci-local.sh replays
it and .xiabo/recipes.json has one Xiabo recipe per job. This tool is the front door:

  ci.sh local --pr N    test the PR's merge result through Xiabo, post commit statuses
  ci.sh local --prs N M test several PRs merged together in one run; statuses go on every head
  ci.sh gh --pr N       (re)run the hosted workflow
  ci.sh status --pr N   per job, which source reported last and how
  ci.sh run RECIPE      any other local build, test or QA run, queued through Xiabo
"""
import argparse
import datetime
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time

CI_WORKFLOW = "ci.yml"
RECIPES_PATH = ".xiabo/recipes.json"
WORKFLOW_PATH = ".github/workflows/ci.yml"
XIABO_APP = "Pacemark"
XIABO_PEAK_GIB = "8"
DEV_PREFIX = "dev-"
DEFAULT_REQUIRES = ["os=macos", "xcode=27"]
ACTIVE_STATES = {"queued", "running", "offloaded"}
HOSTED_ACTIVE = {"queued", "in_progress", "waiting", "pending", "requested"}
STATE_ROOT = os.path.expanduser("~/Library/Application Support/Xiabo/build-queue/runner/receipts")
POLL_SECONDS = 15
MERGEABLE_RETRIES = 12


class CIError(Exception):
    pass


# ---------------------------------------------------------------- process helpers

def run(argv, *, cwd=None, check=True, input_text=None):
    result = subprocess.run(argv, cwd=cwd, text=True, capture_output=True, input=input_text)
    if check and result.returncode:
        detail = (result.stderr or result.stdout).strip()
        raise CIError(f"{shlex.join(argv)} failed ({result.returncode}): {detail}")
    return result


def git(*args, cwd=None, check=True):
    return run(["git", *args], cwd=cwd, check=check).stdout.strip()


def gh_json(*args):
    out = run(["gh", *args]).stdout
    return json.loads(out) if out.strip() else None


def say(text=""):
    print(text, flush=True)


def show_command(argv):
    return shlex.join(argv)


# ---------------------------------------------------------------- job definitions

def parse_jobs(workflow_text):
    """Return [(job key, hosted job name)] in workflow order, read with ruby like ci-local.sh."""
    script = 'require "yaml"; require "json"; puts JSON.generate(YAML.load(STDIN.read).fetch("jobs").map { |k, v| [k, v.fetch("name", k)] })'
    out = run(["ruby", "-e", script], input_text=workflow_text).stdout
    # `changes` is GitHub's path helper (Scripts/ci-ui-changed.sh), not a check with a status.
    return [tuple(pair) for pair in json.loads(out) if pair[0] != HELPER_JOB]


HELPER_JOB = "changes"
# The helper's hosted name. Its success says nothing about the change, so a cancelled run may
# be deleted with it; Scripts/test-ci-tool.sh checks it against ci.yml.
HELPER_NAME = "Changed paths"
UI_GATE = "needs.changes.outputs.ui"


def ui_gated_jobs(workflow_text):
    """Job keys that run only when Scripts/ci-ui-changed.sh says the change can affect the UI."""
    script = 'require "yaml"; require "json"; puts JSON.generate(YAML.load(STDIN.read).fetch("jobs").map { |k, v| [k, v["if"].to_s] })'
    out = run(["ruby", "-e", script], input_text=workflow_text).stdout
    return {key for key, gate in json.loads(out) if UI_GATE in gate}


def ui_changed(root, rev, base=None):
    """The same decision GitHub's `changes` job makes, for the tested revision (against `base` if given)."""
    argv = [os.path.join(root, "Scripts", "ci-ui-changed.sh"), "--rev", rev] + (["--base", base] if base else [])
    return run(argv, cwd=root).stdout.strip() == "true"


def resolve_jobs(jobs, requested):
    """Map --job values (job key or hosted name, any case) to workflow job keys, in workflow order."""
    if not requested:
        return [key for key, _ in jobs]
    chosen = []
    for item in requested:
        needle = item.strip().lower()
        match = next((key for key, name in jobs if needle in (key.lower(), name.lower())), None)
        if match is None:
            known = ", ".join(f"{key} ({name})" for key, name in jobs)
            raise CIError(f"Unknown CI job {item!r}. Known jobs: {known}")
        if match not in chosen:
            chosen.append(match)
    return [key for key, _ in jobs if key in chosen]


def check_recipes(jobs, recipes):
    """Every workflow job needs exactly one recipe that runs it through ci-local.sh."""
    keys = [key for key, _ in jobs]
    problems = []
    for key in keys:
        recipe = recipes.get(key)
        if not isinstance(recipe, dict):
            problems.append(f"no recipe for job {key}")
        elif recipe.get("command") != ["Scripts/ci-local.sh", key]:
            problems.append(f"recipe {key} must run Scripts/ci-local.sh {key}")
        elif not any(str(item).startswith("os=") for item in recipe.get("requires", [])):
            problems.append(f"recipe {key} needs an os= requirement")
    for key, recipe in recipes.items():
        if key.startswith(DEV_PREFIX):
            if not any(str(item).startswith("os=") for item in recipe.get("requires", [])):
                problems.append(f"recipe {key} needs an os= requirement")
        elif key not in keys:
            problems.append(f"recipe {key} has no job in ci.yml (name non-CI recipes {DEV_PREFIX}*)")
    return problems


# ---------------------------------------------------------------- statuses

def short(sha):
    return (sha or "")[:7]


STATUS_LIMIT = 140  # GitHub rejects longer commit status descriptions


def batch_label(numbers, room):
    """`batch #A #B · merge together`, or `batch #A…#Z (N PRs) · merge together` when the list
    does not fit in `room`. Numbers are never cut."""
    listed = "batch " + " ".join(f"#{number}" for number in numbers) + " · merge together"
    if len(listed) <= room:
        return listed
    return f"batch #{numbers[0]}…#{numbers[-1]} ({len(numbers)} PRs) · merge together"


def describe_status(state, *, job_id, runner, tested, base, seconds=None, note=None, batch=None, skipped=False):
    """The commit status description. `tested` and `base` are SHAs; base may be None for --rev runs.

    The final wording is built first and then fitted to GitHub's 140 characters: a failure
    `note` ("live QA could not run: ...") is trimmed, a long batch list collapses to its first
    and last PR. The fields `status` parses always survive; anything that still cannot fit
    raises CIError, before any hosted run is touched."""
    words = {"pending": "queued or running", "success": "passed", "failure": "failed", "error": "did not finish"}
    where = f"merge {short(tested)} on {short(base)}" if base else f"rev {short(tested)}"
    tail = [where] + ([f"{int(seconds // 60)}m{int(seconds % 60):02d}s"] if seconds is not None else [])
    head = f"Xiabo #{job_id} on {runner or 'pending runner'}"
    word = "skipped: no UI paths changed" if skipped else words[state]
    if batch:
        tail.append(batch_label(batch, STATUS_LIMIT - len(" · ".join([head, word, *tail, ""]))))
    if note and state != "success":
        note = " ".join(note.replace("·", "-").split())
        room = STATUS_LIMIT - len(" · ".join([head, "", *tail])) - len("failed: ")
        word = "failed: " + (note if len(note) <= room else note[:max(room - 1, 0)].rstrip() + "…")
    text = " · ".join([head, word, *tail])
    if len(text) > STATUS_LIMIT:
        raise CIError(f"Status description is {len(text)} characters, over GitHub's {STATUS_LIMIT}: {text}")
    return text


LIVE_QA_MARKER = re.compile(r"live QA could not run: (?P<label>[^:\n]*): (?P<reason>[^\n]*)")


def live_qa_note(log_text):
    """If a job's log says live QA could not run (Scripts/qa/require-live.sh), the status note, else None."""
    found = None
    for found in LIVE_QA_MARKER.finditer(log_text or ""):
        pass
    return f"live QA could not run: {found.group('reason').strip().rstrip('*').strip()}" if found else None


STATUS_PATTERN = re.compile(r"^Xiabo #(\d+) on (\S+) · .*? · (?:merge (\w+) on (\w+)|rev (\w+))")


def parse_status_description(text):
    """Inverse of describe_status for the fields `status` needs; None for other sources."""
    found = STATUS_PATTERN.match(text or "")
    if not found:
        return None
    job_id, runner, merge, base, rev = found.groups()
    return {"job": int(job_id), "runner": runner, "merge": merge, "base": base, "rev": rev}


def state_for(xiabo_state):
    return "success" if xiabo_state == "passed" else "failure" if xiabo_state == "failed" else "error"


def parse_time(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")) if text else None


def check_run_state(run_):
    if run_.get("status") != "completed":
        return "pending"
    # GitHub skips the UI-gated job when Scripts/ci-ui-changed.sh finds no UI paths: that is green.
    return {"success": "success", "skipped": "success", "failure": "failure",
            "timed_out": "failure"}.get(run_.get("conclusion"), "error")


def latest_reports(job_names, statuses, check_runs):
    """For each hosted job name, the newest report from each source: {name: {source: report}}."""
    reports = {name: {} for name in job_names}
    for item in statuses:  # newest first
        name = item["context"]
        if name in reports and "xiabo" not in reports[name]:
            reports[name]["xiabo"] = {
                "state": item["state"], "when": parse_time(item.get("updated_at") or item.get("created_at")),
                "detail": item.get("description") or "", "meta": parse_status_description(item.get("description")),
            }
    for item in sorted(check_runs, key=lambda r: r.get("started_at") or "", reverse=True):
        name = item["name"]
        if name in reports and "github" not in reports[name]:
            reports[name]["github"] = {
                "state": check_run_state(item), "when": parse_time(item.get("completed_at") or item.get("started_at")),
                "started": parse_time(item.get("started_at")), "detail": item.get("conclusion") or item.get("status") or "",
                "meta": None,
            }
    return reports


def is_fresh(source, report, base_sha, base_date):
    """Does this report's tested result contain the current base?"""
    if source == "xiabo":
        meta = report["meta"]
        return bool(meta and meta["base"] and base_sha.startswith(meta["base"]))
    # The hosted merge ref follows the base, so a run that began after the base tip landed tested it.
    return bool(report.get("started") and base_date and report["started"] >= base_date)


def assess(reports, base_sha, base_date):
    """Return (rows, problems). A job is green when its newest report is a success on a fresh base."""
    rows, problems = [], []
    for name, by_source in reports.items():
        if not by_source:
            rows.append((name, None, None, False))
            problems.append(f"{name}: no report for this head")
            continue
        source, report = max(by_source.items(), key=lambda kv: kv[1]["when"])
        fresh = is_fresh(source, report, base_sha, base_date)
        rows.append((name, source, report, fresh))
        if report["state"] != "success":
            problems.append(f"{name}: latest report is {report['state']} ({source})")
        elif not fresh:
            problems.append(f"{name}: result does not contain the current base")
    return rows, problems


# ---------------------------------------------------------------- GitHub access

def repo_slug(explicit=None):
    if explicit:
        return explicit
    url = git("remote", "get-url", "origin")
    found = re.search(r"github\.com[:/]([^/]+/[^/.]+?)(?:\.git)?/?$", url)
    if not found:
        raise CIError(f"Cannot read a GitHub repository from origin {url!r}. Pass --repo-slug OWNER/NAME.")
    return found.group(1)


def api(path, *extra):
    return gh_json("api", path, *extra)


def pull_request(slug, number):
    """The PR, once GitHub has computed mergeability."""
    for attempt in range(MERGEABLE_RETRIES):
        pr = api(f"repos/{slug}/pulls/{number}")
        if pr["state"] != "open":
            raise CIError(f"PR #{number} is {pr['state']}. CI tests open PRs.")
        if pr.get("mergeable") is not None:
            if pr["mergeable"] is False:
                raise CIError(
                    f"PR #{number} is not mergeable (state {pr.get('mergeable_state')}). "
                    "Resolve the conflict with the base first, then run CI again."
                )
            return pr
        time.sleep(5)
    raise CIError(f"GitHub has not computed whether PR #{number} is mergeable. Try again in a minute.")


def local_merge(root, number, head_sha, base_ref, base_tip):
    """Merge head into the base tip the way GitHub does, for when its merge ref lags the base."""
    ref = f"refs/pacemark-ci/pr-{number}-local-merge"
    run(["git", "fetch", "--quiet", "origin", f"+refs/pull/{number}/head:refs/pacemark-ci/pr-{number}-head",
         f"+refs/heads/{base_ref}:refs/pacemark-ci/base-{base_ref}"], cwd=root)
    merged = run(["git", "merge-tree", "--write-tree", "--no-messages", base_tip, head_sha], cwd=root, check=False)
    if merged.returncode:
        raise CIError(f"PR #{number} does not merge cleanly into {base_ref} {short(base_tip)}.")
    env = {**os.environ, "GIT_AUTHOR_NAME": "Pacemark CI", "GIT_AUTHOR_EMAIL": "ci@invalid", "GIT_AUTHOR_DATE": "@0 +0000",
           "GIT_COMMITTER_NAME": "Pacemark CI", "GIT_COMMITTER_EMAIL": "ci@invalid", "GIT_COMMITTER_DATE": "@0 +0000"}
    tree = merged.stdout.split()[0]
    commit = subprocess.run(["git", "commit-tree", tree, "-p", base_tip, "-p", head_sha, "-m", f"Merge PR #{number} into {base_ref}"],
                            cwd=root, env=env, text=True, capture_output=True, check=True).stdout.strip()
    run(["git", "update-ref", ref, commit], cwd=root)
    return commit


CI_IDENTITY = {"GIT_AUTHOR_NAME": "Pacemark CI", "GIT_AUTHOR_EMAIL": "ci@invalid", "GIT_AUTHOR_DATE": "@0 +0000",
               "GIT_COMMITTER_NAME": "Pacemark CI", "GIT_COMMITTER_EMAIL": "ci@invalid", "GIT_COMMITTER_DATE": "@0 +0000"}


def batch_key(numbers):
    return "batch-" + "-".join(str(number) for number in sorted(numbers))


def merge_tree(root, ours, theirs):
    """The merged tree of two commits, or None when they conflict."""
    merged = run(["git", "merge-tree", "--write-tree", "--no-messages", ours, theirs], cwd=root, check=False)
    return merged.stdout.split()[0] if merged.returncode == 0 else None


def commit_tree(root, tree, parents, message):
    argv = ["git", "commit-tree", tree, *[item for parent in parents for item in ("-p", parent)], "-m", message]
    return subprocess.run(argv, cwd=root, env={**os.environ, **CI_IDENTITY}, text=True, capture_output=True,
                          check=True).stdout.strip()


def conflict_message(root, base_tip, merged, number, head):
    """Name what PR `number` conflicts with: the base, or the first earlier PR in the batch."""
    if merge_tree(root, base_tip, head) is None:
        return f"PR #{number} does not merge cleanly into the base {short(base_tip)}."
    for other, other_head in merged:
        tree = merge_tree(root, base_tip, other_head)
        if tree is None:
            continue
        alone = commit_tree(root, tree, [base_tip, other_head], f"Merge PR #{other}")
        if merge_tree(root, alone, head) is None:
            return f"PR #{number} conflicts with PR #{other}."
    return f"PR #{number} conflicts with the combination of " + ", ".join(f"#{other}" for other, _ in merged) + "."


def combine_heads(root, base_tip, heads):
    """Merge every (number, head) onto base_tip in order; return one commit whose only parent is base_tip.

    One parent matters: Scripts/ci-ui-changed.sh diffs the tested revision against its first
    parent, so a chain of merge commits would hide all but the last PR's paths from it."""
    current, merged = base_tip, []
    for number, head in heads:
        tree = merge_tree(root, current, head)
        if tree is None:
            raise CIError(conflict_message(root, base_tip, merged, number, head)
                          + " Leave it out of the batch and run it alone (ci.sh local --pr N).")
        current = commit_tree(root, tree, [current, head], f"Merge PR #{number}")
        merged.append((number, head))
    tree = git("rev-parse", f"{current}^{{tree}}", cwd=root)
    listed = ", ".join(f"#{number} ({short(head)})" for number, head in heads)
    # The trailer tells Scripts/ci-ui-changed.sh (also in the Xiabo replay) which base to diff against.
    return commit_tree(root, tree, [base_tip], f"CI batch: PRs {listed} on {short(base_tip)}\n\nPacemark-CI-Base: {base_tip}")


def fetch_batch(root, slug, numbers):
    """Return ([(number, head)], base ref, base tip, combined commit) for `--prs`."""
    if len(set(numbers)) != len(numbers):
        raise CIError("--prs lists a PR twice.")
    prs = [pull_request(slug, number) for number in numbers]
    bases = {pr["base"]["ref"] for pr in prs}
    if len(bases) != 1:
        raise CIError("The PRs in a batch must share one base branch; these target " + ", ".join(sorted(bases)) + ".")
    base_ref = bases.pop()
    key = batch_key(numbers)
    refspecs = [f"+refs/heads/{base_ref}:refs/pacemark-ci/{key}-base"]
    refspecs += [f"+refs/pull/{number}/head:refs/pacemark-ci/{key}-pr-{number}" for number in numbers]
    run(["git", "fetch", "--quiet", "origin", *refspecs], cwd=root)
    base_tip = git("rev-parse", f"refs/pacemark-ci/{key}-base", cwd=root)
    heads = []
    for number, pr in zip(numbers, prs):
        fetched = git("rev-parse", f"refs/pacemark-ci/{key}-pr-{number}", cwd=root)
        if fetched != pr["head"]["sha"]:
            raise CIError(f"PR #{number} head moved while fetching ({short(fetched)} vs {short(pr['head']['sha'])}). Run again.")
        heads.append((number, fetched))
    combined = combine_heads(root, base_tip, heads)
    run(["git", "update-ref", f"refs/pacemark-ci/{key}", combined], cwd=root)
    return heads, base_ref, base_tip, combined


def fetch_merge_ref(root, slug, number, head_sha, base_ref):
    """The PR's merge result: GitHub's refs/pull/N/merge when it is current, else the same merge made locally."""
    ref = f"refs/pacemark-ci/pr-{number}-merge"
    last = ""
    for attempt in range(3):
        run(["git", "fetch", "--quiet", "origin", f"+refs/pull/{number}/merge:{ref}"], cwd=root)
        merge = git("rev-parse", ref, cwd=root)
        parents = git("rev-list", "--parents", "-n", "1", merge, cwd=root).split()[1:]
        base_tip = api(f"repos/{slug}/branches/{base_ref}")["commit"]["sha"]
        if len(parents) == 2 and parents[1] == head_sha and parents[0] == base_tip:
            return merge, base_tip
        last = f"merge ref {short(merge)} has parents {[short(p) for p in parents]}; want head {short(head_sha)} on base {short(base_tip)}"
        pull_request(slug, number)  # asking for mergeability makes GitHub refresh the merge ref
        time.sleep(5)
    say(f"  GitHub's merge ref lags ({last}); merging {short(head_sha)} into {base_ref} {short(base_tip)} locally")
    return local_merge(root, number, head_sha, base_ref, base_tip), base_tip


def post_status(slug, sha, context, state, description, *, dry_run, target_url=None):
    argv = ["gh", "api", f"repos/{slug}/statuses/{sha}", "-f", f"state={state}", "-f", f"context={context}",
            "-f", f"description={description}"]
    if target_url:
        argv += ["-f", f"target_url={target_url}"]
    if dry_run:
        say(f"  would post status {state:<7} on {short(sha)}  [{context}]  {description}")
        return
    run(argv)


def hosted_runs(slug, head):
    return gh_json("run", "list", "--repo", slug, "--workflow", CI_WORKFLOW, "--commit", head,
                   "--json", "databaseId,status,event,url,createdAt,attempt", "--limit", "20") or []


def real_results(jobs):
    """Names of jobs that passed or failed: results worth keeping. A passed `Changed paths`
    helper is not one; it says nothing about the change."""
    return [job.get("name") for job in jobs
            if job.get("conclusion") not in (None, "cancelled", "skipped")
            and not (job.get("name") == HELPER_NAME and job.get("conclusion") == "success")]


def pr_hosted_runs(slug, head):
    """ci.yml runs on `head`, with the event, attempt and the PRs GitHub ties them to."""
    data = api(f"repos/{slug}/actions/workflows/{CI_WORKFLOW}/runs?head_sha={head}&per_page=50") or {}
    return data.get("workflow_runs", [])


def cancel_hosted(slug, head, number, *, dry_run):
    """Cancel PR `number`'s own active hosted runs on `head` that have no result yet.

    Returns [(run id, attempt)] actually cancelled; only those may be deleted afterwards.
    Left alone and reported: other events (push, workflow_dispatch), runs GitHub ties to another
    PR or to none (fork PRs), reruns (attempt > 1: deleting would take earlier attempts with it),
    and runs where a job already passed or failed (a cancelled check would then block the merge
    and could not be deleted). Those finish on their own."""
    cancelled = []
    try:
        runs = pr_hosted_runs(slug, head)
    except CIError as error:
        if not dry_run:
            raise
        say(f"  would cancel PR #{number}'s queued or running hosted runs (not looked up: {str(error)[-60:]})")
        return cancelled
    for item in runs:
        if item.get("status") not in HOSTED_ACTIVE:
            continue
        ident, attempt = item["id"], item.get("run_attempt") or 1
        numbers = [pr.get("number") for pr in item.get("pull_requests") or []]
        if item.get("event") != "pull_request":
            say(f"  left hosted run {ident} alone: a {item.get('event')} run, not this PR's")
            continue
        if numbers != [number]:
            why = "GitHub ties it to no PR (a fork PR?)" if not numbers else f"it belongs to PR {', '.join(f'#{n}' for n in numbers)}"
            say(f"  left hosted run {ident} alone: {why}")
            continue
        if attempt != 1:
            say(f"  left hosted run {ident} running: attempt {attempt}; cancelling a rerun would hide earlier results")
            continue
        try:
            real = real_results((api(f"repos/{slug}/actions/runs/{ident}/jobs?per_page=100") or {}).get("jobs", []))
        except CIError as error:  # one run's lookup failing must not lose the cancels already made
            say(f"  left hosted run {ident} alone: could not read its jobs ({str(error)[-80:]})")
            continue
        if real:
            say(f"  left hosted run {ident} running: {', '.join(real)} already reported, so a cancel would leave a blocking check")
            continue
        if dry_run:
            say(f"  would cancel hosted run {ident} ({item['status']}) {item.get('html_url', '')}")
            continue
        result = run(["gh", "run", "cancel", str(ident), "--repo", slug], check=False)
        if result.returncode:
            say(f"  could not cancel hosted run {ident}: {(result.stderr or result.stdout).strip()[-120:]}")
            continue
        say(f"  cancelled hosted run {ident} ({item['status']})")
        record_cancel(slug, number, head, ident, attempt)
        cancelled.append((ident, attempt))
    return cancelled


def cancel_ledger_path():
    """Where ci.sh records the hosted runs it cancelled, shared by every worktree of the repo."""
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    return os.path.join(common, "pacemark-ci", "cancelled.json")


def read_cancel_ledger():
    try:
        with open(cancel_ledger_path()) as handle:
            return json.load(handle)
    except (OSError, ValueError, CIError):
        return []


def write_cancel_ledger(entries):
    path = cancel_ledger_path()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as handle:
        json.dump(entries, handle, indent=1)
    os.replace(path + ".tmp", path)


def update_cancel_ledger(change):
    """Read, change and write the ledger under an exclusive lock, so concurrent ci.sh runs in
    other worktrees of the same repository never drop each other's entries."""
    import fcntl
    path = cancel_ledger_path()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            entries = read_cancel_ledger()
            changed = change(entries)
            if changed != entries:
                write_cancel_ledger(changed)
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def record_cancel(slug, number, head, ident, attempt):
    """Note a cancel GitHub accepted, so a later run can clean it up and tell it from a hand cancel."""
    entry = {"repo": slug, "pr": number, "head": head, "run": ident, "attempt": attempt}
    try:
        update_cancel_ledger(lambda entries: [e for e in entries if (e.get("run"), e.get("attempt")) != (ident, attempt)] + [entry])
    except (OSError, CIError) as error:
        say(f"  could not record the cancel of hosted run {ident}: {error}")


def forget_cancel(ident):
    try:
        update_cancel_ledger(lambda entries: [e for e in entries if e.get("run") != ident])
    except (OSError, CIError) as error:
        say(f"  could not update the cancel record for hosted run {ident}: {error}")


def owned_cancelled_runs(slug, head, number):
    """Runs an earlier `ci.sh local` cancelled for PR `number` on `head` but never cleaned up (a
    timeout, a slow cancel): recorded in the cancel ledger, and still this PR's settled, cancelled
    first attempt. A run cancelled by hand is not in the ledger and is left alone. Returned as
    [(run id, 1)] for clear_cancelled_hosted, which still deletes only those with no real result."""
    recorded = {e.get("run") for e in read_cancel_ledger()
                if e.get("repo") == slug and e.get("pr") == number and e.get("head") == head and e.get("attempt") == 1}
    return [(item["id"], 1) for item in pr_hosted_runs(slug, head)
            if item["id"] in recorded
            and item.get("event") == "pull_request" and item.get("run_attempt") == 1
            and item.get("status") == "completed" and item.get("conclusion") == "cancelled"
            and [pr.get("number") for pr in item.get("pull_requests") or []] == [number]]


def disposable_cancelled_run(run_, jobs, attempt):
    """Is this hosted run only what our own cancel left behind, with no result worth keeping?

    Only the first attempt (DELETE removes every attempt, and the jobs list shows only the
    latest), only when the run itself concluded cancelled, and only when no job passed or
    failed (`real_results`)."""
    if attempt != 1 or run_.get("run_attempt") != 1:
        return False
    if run_.get("status") != "completed" or run_.get("conclusion") != "cancelled":
        return False
    return not real_results(jobs)


def clear_cancelled_hosted(slug, cancelled, *, wait=60, blocking=None):
    """Delete the hosted runs this invocation cancelled, once each has settled as cancelled.

    A cancelled check run keeps its job's name, and GitHub's required checks count it as a
    failure beside the passing local status of the same name, so auto-merge never fires.
    Runs we did not cancel (manual dispatches, reruns, runs started later) are never touched.
    Returns the number deleted; the caller must post a status afterwards so auto-merge re-checks.
    Runs whose cancelled check stays behind are appended to `blocking` if given. A run leaves the
    cancel ledger once deleted, already gone, or kept after it settled.
    """
    deleted = 0
    deadline = time.time() + wait
    for ident, attempt in cancelled:
        while True:
            run_ = api(f"repos/{slug}/actions/runs/{ident}") or {}
            if run_.get("status") == "completed" or time.time() > deadline:
                break
            time.sleep(5)
        jobs = (api(f"repos/{slug}/actions/runs/{ident}/jobs?filter=all&per_page=100") or {}).get("jobs", [])
        if not disposable_cancelled_run(run_, jobs, attempt):
            say(f"  kept hosted run {ident} ({run_.get('status')}/{run_.get('conclusion')}, attempt {run_.get('run_attempt')})"
                + ("; it may block the merge" if run_.get("status") != "completed" else ""))
            if real_results(jobs) and any(job.get("conclusion") == "cancelled" for job in jobs):
                say(f"  WARNING: hosted run {ident} has a real result and a cancelled job (a job finished mid-cancel); "
                    f"its cancelled check blocks the merge. Recover with: gh run rerun {ident} --failed --repo {slug}")
            # Its cancelled check still blocks while the run is running or settled as cancelled. Such a
            # run stays in the ledger, so a retry finds it again and reports it again.
            still_blocks = run_.get("status") != "completed" or run_.get("conclusion") == "cancelled"
            if still_blocks:
                if blocking is not None:
                    blocking.append(ident)
            else:
                forget_cancel(ident)  # settled with no cancelled check, e.g. finished before the cancel
            continue
        result = run(["gh", "api", "-X", "DELETE", f"repos/{slug}/actions/runs/{ident}"], check=False)
        detail = (result.stderr or result.stdout).strip()
        if result.returncode == 0:
            deleted += 1
            forget_cancel(ident)
            say(f"  deleted cancelled hosted run {ident} so its check runs stop blocking the merge")
        elif "404" in detail or "Not Found" in detail:
            forget_cancel(ident)
            say(f"  hosted run {ident} was already gone")
        else:
            if blocking is not None:
                blocking.append(ident)
            say(f"  could not delete cancelled hosted run {ident}: {detail[-120:]}")
    return deleted


# ---------------------------------------------------------------- xiabo

def xiabo_submit_argv(root, rev, key, recipe, worker=None):
    pin = worker or (recipe.get("ci") or {}).get("pin")
    argv = ["xiabo", "submit", "--repo", root, "--rev", rev, "--app", XIABO_APP, "--platform", "macos",
            "--peak", XIABO_PEAK_GIB, "--recipe", key]
    if pin:
        argv += ["--worker", pin]
    return argv


def xiabo_adhoc_argv(root, rev, command, *, pin_local, worker=None):
    argv = ["xiabo", "submit", "--repo", root, "--rev", rev, "--app", XIABO_APP, "--platform", "macos",
            "--peak", XIABO_PEAK_GIB]
    for item in DEFAULT_REQUIRES:
        argv += ["--requires", item]
    pin = worker or ("local" if pin_local else None)
    if pin:
        argv += ["--worker", pin]
    return argv + ["--", *command]


def xiabo_json(*args):
    out = run(["xiabo", *args]).stdout
    return json.loads(out)


def wait_for_jobs(ids, timeout):
    """Block until every Xiabo job is finished; return {id: job record}."""
    deadline = time.monotonic() + timeout
    last_seen = {}
    while True:
        jobs = {job["id"]: job for job in xiabo_json("status")["jobs"] if job["id"] in ids}
        missing = set(ids) - set(jobs)
        if missing:
            raise CIError(f"Xiabo has no record of job(s) {sorted(missing)}")
        for ident, job in sorted(jobs.items()):
            marker = (job["state"], (job.get("execution_host") or job.get("assigned_host") or {}).get("id"))
            if last_seen.get(ident) != marker:
                last_seen[ident] = marker
                where = marker[1] or job.get("wait_reason") or "waiting for a runner"
                say(f"  xiabo #{ident}: {job['state']} ({where})")
        if all(job["state"] not in ACTIVE_STATES for job in jobs.values()):
            return jobs
        if time.monotonic() > deadline:
            raise CIError("Timed out waiting for Xiabo. The jobs keep running; run the same command to attach again.")
        time.sleep(POLL_SECONDS)


def job_log(ident):
    path = os.path.join(STATE_ROOT, str(ident), "output.log")
    try:
        with open(path, errors="replace") as handle:
            return path, handle.read()
    except OSError:
        return path, ""


def log_tail(ident, lines=40):
    path = os.path.join(STATE_ROOT, str(ident), "output.log")
    try:
        with open(path, errors="replace") as handle:
            return path, handle.read().splitlines()[-lines:]
    except OSError:
        return path, []


# ---------------------------------------------------------------- commands

def load_definitions(root, rev):
    jobs = parse_jobs(git("show", f"{rev}:{WORKFLOW_PATH}", cwd=root))
    try:
        recipes = json.loads(git("show", f"{rev}:{RECIPES_PATH}", cwd=root))
    except CIError as error:
        raise CIError(f"{rev[:7]} has no {RECIPES_PATH}; merge or rebase onto a base that has it. {error}")
    problems = check_recipes(jobs, recipes)
    if problems:
        raise CIError("Xiabo recipes disagree with ci.yml: " + "; ".join(problems))
    return jobs, recipes


def resolve_target(args, root, slug):
    """Return (head sha, tested sha, base sha or None, label) for local/status/gh commands."""
    if args.pr:
        pr = pull_request(slug, args.pr)
        head, base_ref = pr["head"]["sha"], pr["base"]["ref"]
        if args.command == "local":
            merge, base = fetch_merge_ref(root, slug, args.pr, head, base_ref)
            return head, merge, base, f"PR #{args.pr} head {short(head)}, merge result {short(merge)} on {base_ref} {short(base)}"
        return head, None, pr["base"]["sha"], f"PR #{args.pr} head {short(head)}"
    rev = git("rev-parse", "--verify", f"{args.rev}^{{commit}}", cwd=root)
    return rev, rev, None, f"revision {short(rev)}"


def command_local(args):
    if getattr(args, "prs", None):
        return command_local_batch(args)
    root = git("rev-parse", "--show-toplevel")
    slug = repo_slug(args.repo_slug)
    head, tested, base, label = resolve_target(args, root, slug)
    jobs, recipes = load_definitions(root, tested)
    names = dict(jobs)
    selected = resolve_jobs(jobs, args.job)
    say(f"Testing {label}")
    say(f"Jobs: {', '.join(names[key] for key in selected)}" + ("  [dry run]" if args.dry_run else ""))
    if not args.dry_run and not shutil.which("xiabo"):
        raise CIError("xiabo is not installed. Run `xiabo install-cli`, or use `ci.sh gh` to run on GitHub.")

    submitted = {}
    gated = ui_gated_jobs(git("show", f"{tested}:{WORKFLOW_PATH}", cwd=root))
    skipped = [key for key in selected if key in gated and not ui_changed(root, tested)]
    for key in skipped:
        say(f"  skipped {names[key]}: no UI paths changed (Scripts/ci-ui-changed.sh)")
        post_status(slug, head, names[key], "success",
                    describe_status("success", job_id=0, runner="skipped", tested=tested, base=base, skipped=True),
                    dry_run=args.dry_run)
    for key in selected:
        if key in skipped:
            continue
        argv = xiabo_submit_argv(root, tested, key, recipes[key], args.worker)
        if args.dry_run:
            say(f"  would run: {show_command(argv)}")
            submitted[key] = None
        else:
            result = json.loads(run(argv).stdout)
            submitted[key] = result["id"]
            say(f"  submitted {names[key]} as xiabo #{result['id']}" + (" (already queued, attached)" if result.get("reused") else ""))
        post_status(slug, head, names[key], "pending",
                    describe_status("pending", job_id=submitted[key] or "?", runner=None, tested=tested, base=base),
                    dry_run=args.dry_run)

    # Decided before skipped jobs drop out: only a run that covers every job of a PR replaces
    # its hosted CI. The cancel waits until every local job has passed: until then the hosted
    # run is a harmless fallback, and a timeout or failure leaves nothing cancelled behind.
    replaces_hosted = len(selected) == len(jobs) and bool(args.pr)
    if not args.pr:
        say("  hosted runs left alone: --rev has no PR whose runs it could replace")
    elif not replaces_hosted:
        say("  hosted runs left alone: only some jobs were selected")
    selected = [key for key in selected if key not in skipped]
    if args.dry_run:
        if replaces_hosted:
            cancel_hosted(slug, head, args.pr, dry_run=True)
        for key in selected:
            post_status(slug, head, names[key], "success",
                        describe_status("success", job_id="<id>", runner="<runner>", tested=tested, base=base, seconds=0),
                        dry_run=True)
        return 0

    finished = wait_for_jobs(set(submitted.values()), args.timeout)
    failed = False
    say()
    results = {}
    for key in selected:
        ident = submitted[key]
        results[key] = summarize_job(ident, finished[ident], names[key])
        failed = failed or results[key][0] != "success"
    # Every description is built (and checked against GitHub's limit) before hosted CI is touched.
    final = []
    for key in selected:
        state, runner, seconds, note = results[key]
        final.append((names[key], state, describe_status(state, job_id=submitted[key], runner=runner, tested=tested,
                                                         base=base, seconds=seconds, note=note)))
    reposts = [(names[key], "success", describe_status("success", job_id=0, runner="skipped", tested=tested, base=base,
                                                       skipped=True)) for key in skipped]
    deleted = 0
    if replaces_hosted and not failed:
        # Before the final statuses: auto-merge re-checks on a status event, not on a deletion.
        try:
            cancelled = cancel_hosted(slug, head, args.pr, dry_run=False)
            # Also this PR's runs an earlier run cancelled but never cleaned up (timeout, slow cancel).
            try:
                cancelled += [item for item in owned_cancelled_runs(slug, head, args.pr) if item not in cancelled]
            except CIError as error:
                say(f"  could not look for earlier cancelled hosted runs: {str(error)[-120:]}")
            deleted = clear_cancelled_hosted(slug, cancelled) if cancelled else 0
        except CIError as error:
            say(f"  could not replace the hosted runs: {str(error)[-120:]}")
    # Every job skipped: re-post a skipped status so a status event follows the deletion.
    for context, state, description in (reposts if deleted and not selected else []) + final:
        post_status(slug, head, context, state, description, dry_run=False)
    if args.pr:
        # Not pull_request(): the statuses just posted may have let auto-merge close the PR.
        base_ref = api(f"repos/{slug}/pulls/{args.pr}")["base"]["ref"]
        base_now = api(f"repos/{slug}/branches/{base_ref}")["commit"]["sha"]
        if base_now != base:
            say(f"\nNote: the base moved to {short(base_now)} while CI ran; the result tested contains {short(base)}. Run again before merging.")
    say(f"\n{'FAILED' if failed else 'PASSED'}: statuses posted on {short(head)}")
    return 1 if failed else 0


def command_local_batch(args):
    """`local --prs`: one Xiabo run of the PRs merged together; on a pass, the statuses go on every head.

    A failure posts nothing on the PR heads: the run cannot tell which PR broke it."""
    root = git("rev-parse", "--show-toplevel")
    slug = repo_slug(args.repo_slug)
    numbers = args.prs
    heads, base_ref, base, tested = fetch_batch(root, slug, numbers)
    jobs, recipes = load_definitions(root, tested)
    names = dict(jobs)
    selected = resolve_jobs(jobs, args.job)
    say(f"Testing PRs {', '.join(f'#{n} {short(h)}' for n, h in heads)} merged together as {short(tested)} "
        f"on {base_ref} {short(base)} (ref refs/pacemark-ci/{batch_key(numbers)})")
    say(f"Jobs: {', '.join(names[key] for key in selected)}" + ("  [dry run]" if args.dry_run else ""))
    if not args.dry_run and not shutil.which("xiabo"):
        raise CIError("xiabo is not installed. Run `xiabo install-cli`, or use `ci.sh gh` to run on GitHub.")

    gated = ui_gated_jobs(git("show", f"{tested}:{WORKFLOW_PATH}", cwd=root))
    skipped = [key for key in selected if key in gated and not ui_changed(root, tested, base)]
    for key in skipped:
        say(f"  skipping {names[key]}: no UI paths changed in any PR of the batch (Scripts/ci-ui-changed.sh)")
    submitted = {}
    for key in selected:
        if key in skipped:
            continue
        argv = xiabo_submit_argv(root, tested, key, recipes[key], args.worker)
        if args.dry_run:
            say(f"  would run: {show_command(argv)}")
            submitted[key] = "<id>"
        else:
            result = json.loads(run(argv).stdout)
            submitted[key] = result["id"]
            say(f"  submitted {names[key]} as xiabo #{result['id']}" + (" (already queued, attached)" if result.get("reused") else ""))
    say("  hosted runs keep going until the batch passes; statuses go on the PR heads only then")

    ran = [key for key in selected if key not in skipped]
    results = {}
    if args.dry_run:
        results = {key: ("success", "<runner>", 0, None) for key in ran}
    else:
        finished = wait_for_jobs(set(submitted.values()), args.timeout)
        say()
        for key in ran:
            results[key] = summarize_job(submitted[key], finished[submitted[key]], names[key])
    failed = [names[key] for key in ran if results[key][0] != "success"]
    if failed:
        say(f"\nFAILED: {', '.join(failed)} on the batch; nothing was posted on the PR heads.")
        if len(numbers) > 1:
            half = len(numbers) // 2
            say("To find the PR: run halves (ci.sh local --prs " + " ".join(map(str, numbers[:half]))
                + " / --prs " + " ".join(map(str, numbers[half:])) + ") or each PR with --pr N.")
        return 1

    # Every description is built (and checked against GitHub's limit) before hosted CI is touched.
    statuses = [(names[key], "success", describe_status("success", job_id=0, runner="skipped", tested=tested, base=base,
                                                        batch=numbers, skipped=True)) for key in skipped]
    for key in ran:
        state, runner, seconds, note = results[key]
        statuses.append((names[key], state, describe_status(state, job_id=submitted[key], runner=runner, tested=tested,
                                                            base=base, seconds=seconds, note=note, batch=numbers)))
    if not args.dry_run and not batch_still_tested(slug, heads, base_ref, base, "before touching hosted CI"):
        return 1

    replaces_hosted = len(selected) == len(jobs)  # skipped jobs still count: they are reported too
    blocked = []  # PRs a cancelled hosted check still blocks after cleanup
    unverified = []  # PRs whose earlier recorded cancels could not be looked up
    if replaces_hosted:
        for number, head in heads:
            # Only this PR's own runs, and only now that the batch passed; then delete what was cancelled,
            # plus this PR's runs an earlier batch cancelled (and recorded) but never cleaned up.
            try:
                cancelled = cancel_hosted(slug, head, number, dry_run=args.dry_run)
            except CIError as error:
                say(f"  could not replace the hosted runs of #{number}: {str(error)[-120:]}")
                continue
            if args.dry_run:
                continue
            try:
                cancelled += [item for item in owned_cancelled_runs(slug, head, number) if item not in cancelled]
            except CIError as error:  # still clean up the cancels GitHub already accepted
                say(f"  could not look for earlier cancelled hosted runs of #{number}: {str(error)[-120:]}")
                unverified.append(number)
            if not cancelled:
                continue
            blocking = []
            try:
                clear_cancelled_hosted(slug, cancelled, blocking=blocking)
            except CIError as error:
                say(f"  could not clear the cancelled hosted runs of #{number}: {str(error)[-120:]}")
                blocking = blocking or [ident for ident, _ in cancelled]
            if blocking:
                blocked.append(number)
    # The cleanup waits for runs to settle, so check again right before posting.
    if not args.dry_run and not batch_still_tested(slug, heads, base_ref, base, "after the hosted cleanup"):
        return 1
    for number, head in heads:
        for context, state, description in statuses:
            post_status(slug, head, context, state, description, dry_run=args.dry_run)
    if blocked:
        say("\nWARNING: statuses posted, but a cancelled hosted check still blocks " + ", ".join(f"#{n}" for n in blocked)
            + " (see the runs kept above). Rerun or delete that run, then merge the batch.")
    for number in unverified:
        say(f"\nWARNING: statuses posted, but unable to verify earlier cancelled runs for #{number}; "
            "run the batch again before merging.")
    if blocked or unverified:
        return 1
    say(f"\n{'DRY RUN: would post statuses' if args.dry_run else 'PASSED: statuses posted'} on "
        + ", ".join(f"#{n} {short(h)}" for n, h in heads))
    say("These PRs passed together, not one by one. Merge the whole batch, in order: "
        + ", then ".join(f"#{n}" for n in numbers) + ". Leaving one out means testing the rest again.")
    return 0


def batch_still_tested(slug, heads, base_ref, base, when):
    """Is every PR still open, unchanged, on the tested base tip, and without auto-merge?

    Auto-merge would land a PR alone as soon as its statuses arrive, so a batch refuses it."""
    moved, auto = [], []
    tip = api(f"repos/{slug}/branches/{base_ref}")["commit"]["sha"]
    if tip != base:
        moved.append(f"{base_ref} moved {short(base)} -> {short(tip)}")
    for number, head in heads:
        pr = api(f"repos/{slug}/pulls/{number}")
        if pr.get("state") != "open":
            moved.append(f"PR #{number} is {pr.get('state')}")
        elif pr["head"]["sha"] != head:
            moved.append(f"PR #{number} head moved {short(head)} -> {short(pr['head']['sha'])}")
        elif pr["base"]["ref"] != base_ref:
            moved.append(f"PR #{number} now targets {pr['base']['ref']}")
        if pr.get("auto_merge"):
            auto.append(number)
    if auto:
        say(f"\nNOT POSTED ({when}): auto-merge is on for " + ", ".join(f"#{n}" for n in auto)
            + ", which would merge alone as soon as its statuses land. Disable auto-merge on it"
            " (gh pr merge N --disable-auto) or run each PR with --pr N.")
        return False
    if moved:
        say(f"\nNOT POSTED ({when}): the batch passed, but what it tested changed: " + "; ".join(moved)
            + ". Run the batch again.")
        return False
    return True


def summarize_job(ident, job, label):
    """Print one finished Xiabo job; return (state, runner, seconds)."""
    host = job.get("execution_host") or job.get("assigned_host") or {}
    runner = host.get("id")
    seconds = (job["ended"] - job["started"]) if job.get("ended") and job.get("started") else None
    state = state_for(job["state"])
    say(f"{state.upper():8} {label}  xiabo #{ident} on {runner or '?'}  ({job['state']}: {job.get('detail')})")
    note = None
    if state != "success":
        path, tail = log_tail(ident)
        note = live_qa_note(job_log(ident)[1])
        if note:
            say(f"         {note}  (not a code failure: grant Accessibility and Screen Recording to the runner process, see docs/ci.md)")
        say(f"         log: {path}")
        for line in tail:
            say(f"         | {line}")
    return state, runner, seconds, note


def command_run(args):
    """Queue one recipe or ad hoc command through Xiabo and wait: the way to run local builds, tests and QA."""
    root = git("rev-parse", "--show-toplevel")
    rev = git("rev-parse", "--verify", f"{args.rev}^{{commit}}", cwd=root)
    if bool(args.recipe) == bool(args.adhoc):
        raise CIError("Give a recipe name, or a command after `--` (not both).")
    if args.recipe:
        try:
            recipes = json.loads(git("show", f"{rev}:{RECIPES_PATH}", cwd=root))
        except CIError:
            raise CIError(f"{short(rev)} has no {RECIPES_PATH}.")
        if args.recipe not in recipes:
            raise CIError(f"No recipe {args.recipe!r}. Recipes: {', '.join(sorted(recipes))}")
        argv = xiabo_submit_argv(root, rev, args.recipe, recipes[args.recipe], args.worker)
        label = args.recipe
    else:
        argv = xiabo_adhoc_argv(root, rev, args.adhoc, pin_local=args.qa, worker=args.worker)
        label = shlex.join(args.adhoc)
    say(f"Running {label} on {short(rev)} (committed state only; uncommitted edits are not tested)")
    if args.dry_run:
        say(f"  would run: {show_command(argv)}")
        return 0
    if not shutil.which("xiabo"):
        raise CIError("xiabo is not installed. Run `xiabo install-cli`.")
    result = json.loads(run(argv).stdout)
    ident = result["id"]
    say(f"  submitted as xiabo #{ident}" + (" (already queued, attached)" if result.get("reused") else ""))
    job = wait_for_jobs({ident}, args.timeout)[ident]
    state, _, _, _ = summarize_job(ident, job, label)
    say(f"  receipt: xiabo receipt {ident}")
    return 0 if state == "success" else 1


def command_gh(args):
    if not args.pr:
        raise CIError("`gh` needs --pr N.")
    slug = repo_slug(args.repo_slug)
    pr = pull_request(slug, args.pr)
    head = pr["head"]["sha"]
    if ((pr["head"].get("repo") or {}).get("full_name")) != slug:
        say("Fork PR: its pull_request run is the only hosted path; re-push or ask for approval in the Actions tab.")
    runs = [item for item in hosted_runs(slug, head) if item["event"] == "pull_request"]
    if runs:
        latest = max(runs, key=lambda item: item["createdAt"])
        if latest["status"] in HOSTED_ACTIVE:
            say(f"Hosted run {latest['databaseId']} is already {latest['status']}: {latest['url']}")
            return 0
        argv = ["gh", "run", "rerun", str(latest["databaseId"]), "--repo", slug]
    else:
        argv = ["gh", "workflow", "run", CI_WORKFLOW, "--repo", slug, "--ref", pr["head"]["ref"]]
    if args.job:
        say("Note: a hosted rerun covers the whole workflow; --job applies to `local` only.")
    if args.dry_run:
        say(f"would run: {show_command(argv)}")
        return 0
    say(run(argv).stdout.strip() or f"Requested a hosted CI run for PR #{args.pr} head {short(head)}")
    return 0


def command_status(args):
    if not args.pr:
        raise CIError("`status` needs --pr N.")
    root = git("rev-parse", "--show-toplevel")
    slug = repo_slug(args.repo_slug)
    pr = pull_request(slug, args.pr)
    head, base_ref = pr["head"]["sha"], pr["base"]["ref"]
    jobs = parse_jobs(git("show", f"origin/{base_ref}:{WORKFLOW_PATH}", cwd=root, check=False) or open(os.path.join(root, WORKFLOW_PATH)).read())
    names = [name for key, name in jobs if key in resolve_jobs(jobs, args.job)]
    statuses = api(f"repos/{slug}/commits/{head}/statuses?per_page=100")
    checks = api(f"repos/{slug}/commits/{head}/check-runs?per_page=100")["check_runs"]
    base = api(f"repos/{slug}/branches/{base_ref}")["commit"]
    base_date = parse_time(base["commit"]["committer"]["date"])
    rows, problems = assess(latest_reports(names, statuses, checks), base["sha"], base_date)
    say(f"PR #{args.pr}: head {short(head)}, base {base_ref} at {short(base['sha'])}")
    for name, source, report, fresh in rows:
        if report is None:
            say(f"  {name}: no report yet")
            continue
        origin = "local via Xiabo" if source == "xiabo" else "hosted GitHub Actions"
        stamp = report["when"].astimezone().strftime("%H:%M:%S")
        say(f"  {name}: {report['state']:<8} {origin}  {stamp}  {report['detail']}"
            + ("" if fresh else "  [does not contain the current base]"))
    say("Ready to merge on CI: " + ("yes" if not problems else "no"))
    for problem in problems:
        say(f"  - {problem}")
    return 0 if not problems else 1


def build_parser():
    parser = argparse.ArgumentParser(prog="ci.sh", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    for name, text in (("local", "run the jobs through Xiabo and post commit statuses"),
                       ("gh", "run the jobs on GitHub Actions"),
                       ("status", "show which source last reported each job")):
        item = sub.add_parser(name, help=text)
        target = item.add_mutually_exclusive_group(required=True)
        target.add_argument("--pr", type=int, metavar="N", help="pull request number")
        if name == "local":
            target.add_argument("--rev", metavar="SHA", help="a pushed revision without a PR (statuses go on it)")
            target.add_argument("--prs", type=int, nargs="+", metavar="N",
                                help="several PRs merged together onto their base and tested once; "
                                     "on a pass every PR head gets the statuses; merge them together")
            item.add_argument("--worker", help="pin every job to one Xiabo runner")
            item.add_argument("--timeout", type=int, default=10800, help="seconds to wait for Xiabo")
        item.add_argument("--job", action="append", metavar="NAME", help="only this job (key or hosted name); repeatable")
        item.add_argument("--dry-run", action="store_true", help="show what would happen without doing it")
        item.add_argument("--repo-slug", metavar="OWNER/NAME", help="GitHub repository; default from origin")
    item = sub.add_parser("run", help="queue a recipe or `-- command` through Xiabo and wait (local builds, tests, QA)")
    item.add_argument("recipe", nargs="?", help="a recipe from .xiabo/recipes.json, e.g. dev-swift-test")
    item.add_argument("--rev", default="HEAD", help="committed revision to run (default HEAD)")
    item.add_argument("--worker", help="pin to one Xiabo runner")
    item.add_argument("--qa", action="store_true", help="ad hoc command needs the QA display: pin to local")
    item.add_argument("--timeout", type=int, default=10800, help="seconds to wait for Xiabo")
    item.add_argument("--dry-run", action="store_true", help="show what would happen without doing it")
    return parser


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    command = []
    if argv[:1] == ["run"] and "--" in argv:
        split = argv.index("--")
        argv, command = argv[:split], argv[split + 1:]
    args = build_parser().parse_args(argv)
    args.adhoc = command
    try:
        return {"local": command_local, "gh": command_gh, "status": command_status, "run": command_run}[args.command](args)
    except CIError as error:
        print(f"ci: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
