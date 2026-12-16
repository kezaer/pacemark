#!/usr/bin/env python3
"""Run Pacemark builds, tests and merge trains through Xiabo. See docs/ci.md."""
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
import uuid

RECIPES_PATH = ".xiabo/recipes.json"
WORKFLOW_PATH = ".github/workflows/ci.yml"
XIABO_APP = "Pacemark"
XIABO_PEAK_GIB = "8"
DEV_PREFIX = "dev-"
DEFAULT_REQUIRES = ["os=macos", "xcode=27"]
ACTIVE_STATES = {"queued", "running", "offloaded"}
STATE_ROOT = os.path.expanduser("~/Library/Application Support/Xiabo/build-queue/runner/receipts")
POLL_SECONDS = 15
JOB_NAMES = {"swift-package": "swift build + swift test", "mac-app-tests": "Mac app tests"}
MERGE_IDENTITY = {
    "GIT_AUTHOR_NAME": "Pacemark CI", "GIT_AUTHOR_EMAIL": "ci@invalid",
    "GIT_COMMITTER_NAME": "Pacemark CI", "GIT_COMMITTER_EMAIL": "ci@invalid",
}


class CIError(Exception):
    pass


# ---------------------------------------------------------------- process helpers

def run(argv, *, cwd=None, check=True, input_text=None, env=None):
    result = subprocess.run(argv, cwd=cwd, text=True, capture_output=True, input=input_text, env=env)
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
    """Read workflow order; it may give skipped jobs a separate name on GitHub."""
    script = 'require "yaml"; require "json"; puts JSON.generate(YAML.load(STDIN.read).fetch("jobs").keys)'
    keys = json.loads(run(["ruby", "-e", script], input_text=workflow_text).stdout)
    if set(keys) != set(JOB_NAMES):
        raise CIError(f"Unexpected CI jobs: {', '.join(keys)}")
    return [(key, JOB_NAMES[key]) for key in keys]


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
        if key.startswith(DEV_PREFIX) or key == "qa-live":
            if not any(str(item).startswith("os=") for item in recipe.get("requires", [])):
                problems.append(f"recipe {key} needs an os= requirement")
        elif key not in keys:
            problems.append(f"recipe {key} has no job in ci.yml (use qa-live or {DEV_PREFIX}* for on-demand runs)")
    return problems


# ---------------------------------------------------------------- statuses

def short(sha):
    return (sha or "")[:7]


def describe_status(state, *, job_id, runner, tested, base, seconds=None, flaky=()):
    words = {"pending": "queued or running", "success": "passed", "failure": "failed", "error": "did not finish"}
    where = f"merge {tested} on {short(base)}" if base else f"rev {tested}"
    tail = f" · {duration(seconds)}" if seconds is not None else ""
    prefix = f"Xiabo #{job_id} on {runner or 'pending'} · {words[state]}"
    if not flaky:
        return f"{prefix} · {where}{tail}"[:140]
    # Keep the full revision for the ancestry check. GitHub caps descriptions at 140.
    prefix += "; flaky: "
    space = 140 - len(prefix) - len(f" · {where}")
    names = ", ".join(flaky)
    if len(names) > space:
        names = ", ".join(name.split("/")[-1].split("(")[0] for name in flaky)
    if len(names) > space:
        suffix = f"… ({len(flaky)} in log)"
        names = names[:max(0, space - len(suffix))] + suffix
    return f"{prefix}{names} · {where}"


def duration(seconds):
    return f"{int(seconds // 60)}m{int(seconds % 60):02d}s" if seconds is not None else "unknown"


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
    return {"success": "success", "failure": "failure",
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
                "detail": item.get("conclusion") or item.get("status") or "",
                "tested": item.get("head_sha"),
            }
    return reports


def tested_commit(source, report):
    if source == "github":
        return report["tested"]
    meta = report["meta"]
    return (meta["merge"] or meta["rev"]) if meta else None


def contains_base(root, base, tested):
    """Use the commit graph. An unavailable or ambiguous tested SHA is stale."""
    if not tested or not re.fullmatch(r"[0-9a-f]{7,40}", tested):
        return False
    if run(["git", "cat-file", "-e", f"{tested}^{{commit}}"], cwd=root, check=False).returncode:
        if len(tested) != 40:
            return False
        if run(["git", "fetch", "--quiet", "--no-tags", "origin", tested], cwd=root, check=False).returncode:
            return False
    return run(["git", "merge-base", "--is-ancestor", base, tested], cwd=root, check=False).returncode == 0


def assess(reports, is_fresh):
    """Return (rows, problems). A job is green when its newest report is a success on a fresh base."""
    rows, problems = [], []
    for name, by_source in reports.items():
        if not by_source:
            rows.append((name, None, None, False))
            problems.append(f"{name}: no report for this head")
            continue
        source, report = max(by_source.items(), key=lambda kv: kv[1]["when"] or datetime.datetime.min.replace(tzinfo=datetime.timezone.utc))
        fresh = report["state"] == "success" and is_fresh(tested_commit(source, report))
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
    pr = api(f"repos/{slug}/pulls/{number}")
    if pr["state"] != "open":
        raise CIError(f"PR #{number} is {pr['state']}. CI tests open PRs.")
    return pr


def require_same_repository(pr, number):
    head = (pr["head"].get("repo") or {}).get("id")
    base = (pr["base"].get("repo") or {}).get("id")
    if pr.get("isCrossRepository") or head is None or head != base:
        raise CIError(f"PR #{number} is from a fork or its repository could not be verified. Use hosted GitHub Actions CI.")


def fetch_base(root, branch):
    ref = f"refs/remotes/origin/{branch}"
    git("fetch", "--quiet", "--no-tags", "origin", f"+refs/heads/{branch}:{ref}", cwd=root)
    return git("rev-parse", ref, cwd=root)


def fetch_head(root, number, pr):
    ref = f"refs/pacemark-ci/pr-head/{number}"
    git("fetch", "--quiet", "--no-tags", "origin", f"+refs/pull/{number}/head:{ref}", cwd=root)
    head = git("rev-parse", ref, cwd=root)
    if head != pr["head"]["sha"]:
        raise CIError(f"PR #{number} changed while fetching. Run CI again.")
    return head


def merge_pr(root, base, tip, number, pr, head):
    merged = run(["git", "merge-tree", "--write-tree", tip, head], cwd=root, check=False)
    if merged.returncode == 1:
        raise CIError(f"PR #{number} conflicts with the train at {short(tip)}.\n{merged.stdout.strip()}")
    if merged.returncode:
        raise CIError(f"Could not merge PR #{number}: {merged.stderr.strip()}")
    owner, branch = pr["head"]["label"].split(":", 1)
    stamp = git("show", "-s", "--format=%ct", tip, cwd=root)
    head_stamp = git("show", "-s", "--format=%ct", head, cwd=root)
    date = f"@{max(int(stamp), int(head_stamp)) + 1} +0000"
    env = {**os.environ, **MERGE_IDENTITY, "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date}
    return run(["git", "-c", "commit.gpgsign=false", "commit-tree", merged.stdout.splitlines()[0],
                "-p", tip, "-p", head, "-m", f"Merge pull request #{number} from {owner}/{branch}",
                "-m", pr["title"], "-m", f"Pacemark-CI-Base: {base}"], cwd=root, env=env).stdout.strip()


def post_status(slug, sha, context, state, description, *, dry_run):
    argv = ["gh", "api", f"repos/{slug}/statuses/{sha}", "-f", f"state={state}", "-f", f"context={context}",
            "-f", f"description={description}"]
    if dry_run:
        say(f"  would post status {state:<7} on {short(sha)}  [{context}]  {description}")
        return
    run(argv)


def xiabo_submit_argv(root, rev, key, recipe, worker=None):
    pin = worker or (recipe.get("ci") or {}).get("pin")
    argv = ["xiabo", "submit", "--repo", root, "--rev", rev, "--app", XIABO_APP, "--platform", "macos",
            "--peak", XIABO_PEAK_GIB, "--recipe", key]
    if pin:
        argv += ["--worker", pin]
    return argv


def xiabo_adhoc_argv(root, rev, command, *, pin_local, worker=None, check=None):
    argv = ["xiabo", "submit", "--repo", root, "--rev", rev, "--app", XIABO_APP, "--platform", "macos",
            "--peak", XIABO_PEAK_GIB]
    for item in DEFAULT_REQUIRES:
        argv += ["--requires", item]
    pin = worker or ("local" if pin_local else None)
    if pin:
        argv += ["--worker", pin]
    if check:
        argv += ["--check", check]
    # Xiabo reserves its source cache per profile. Keep GUI jobs on the default
    # profile with other Pacemark GUI work, and give Swift CI its own lane.
    if check == "swift-package":
        argv += ["--profile", "pacemark-ci-swift-package"]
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
            return path, handle.read().splitlines()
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


def submit(argv, label):
    if not shutil.which("xiabo"):
        raise CIError("xiabo is not installed. Run `xiabo install-cli`.")
    result = json.loads(run(argv).stdout)
    ident = result["id"]
    say(f"  submitted {label} as xiabo #{ident}" + (" (already queued, attached)" if result.get("reused") else ""))
    return ident


def job_command(root, tested, key, recipe, base, action="ci", extra=(), worker=None):
    pin = worker or (recipe.get("ci") or {}).get("pin")
    return xiabo_adhoc_argv(root, tested, ["Scripts/ci-local.sh", key, base, action, *extra],
                            pin_local=False, worker=pin, check=key)


def run_jobs(root, tested, base, jobs, recipes, timeout, *, action="ci", worker=None, plan=False, pending=None):
    ids = {}
    for key, name in jobs:
        argv = job_command(root, tested, key, recipes[key], base, action, worker=worker)
        if plan:
            say(f"  would run: {show_command(argv)}")
            ids[name] = "<id>"
        else:
            ids[name] = submit(argv, name)
        if pending:
            pending(name, ids[name])
    if plan:
        return {name: ("success", ident, "<runner>", None, ()) for name, ident in ids.items()}

    finished = wait_for_jobs(set(ids.values()), timeout)
    return {name: summarize_job(ident, finished[ident], name) for name, ident in ids.items()}


def summarize_job(ident, job, label):
    """Print queue wait and runtime from Xiabo's timestamps."""
    host = job.get("execution_host") or job.get("assigned_host") or {}
    runner = host.get("id")
    started, ended, queued = (job.get(key) for key in ("started", "ended", "queued"))
    wait = (started or ended) - queued if queued and (started or ended) else None
    seconds = ended - started if ended and started else None
    state = state_for(job["state"])
    say(f"{state.upper():8} {label}  xiabo #{ident} on {runner or '?'}  queue {duration(wait)}, run {duration(seconds)}  ({job['detail']})")
    say(f"         receipt: xiabo receipt {ident}")
    path, lines = job_log(ident)
    flaky = sorted({line.removeprefix("FLAKY: ") for line in lines if line.startswith("FLAKY: ")})
    for test in flaky:
        say(f"FLAKY: {test}")
    if state != "success":
        say(f"         log: {path}")
        for line in lines[-40:]:
            say(f"         | {line}")
    return state, ident, runner, seconds, flaky


def report(slug, heads, name, result, tested, base, *, plan=False):
    state, ident, runner, seconds, flaky = result
    description = describe_status(state, job_id=ident, runner=runner, tested=tested, base=base, seconds=seconds,
                                  flaky=flaky)
    for head in dict.fromkeys(heads):
        post_status(slug, head, name, state, description, dry_run=plan)


def command_local(args):
    root = git("rev-parse", "--show-toplevel")
    slug = repo_slug(args.repo_slug)
    if args.pr:
        pr = pull_request(slug, args.pr)
        require_same_repository(pr, args.pr)
        base = fetch_base(root, pr["base"]["ref"])
        head = fetch_head(root, args.pr, pr)
        tested = merge_pr(root, base, base, args.pr, pr, head)
        check_base = base
    else:
        tested = head = git("rev-parse", "--verify", f"{args.rev}^{{commit}}", cwd=root)
        base = None
        check_base = git("merge-base", tested, "origin/main", cwd=root, check=False) or tested
    jobs, recipes = load_definitions(root, tested)
    selected = [(key, name) for key, name in jobs if key in resolve_jobs(jobs, args.job)]
    say(f"Testing {short(head)} as {short(tested)} on {short(base)}" if base else f"Testing revision {short(tested)}")
    def pending(name, ident):
        report(slug, [head], name, ("pending", ident, None, None, ()), tested, base, plan=args.dry_run)

    results = run_jobs(root, tested, check_base, selected, recipes, args.timeout, worker=args.worker,
                       plan=args.dry_run, pending=pending)
    for name, result in results.items():
        report(slug, [head], name, result, tested, base, plan=args.dry_run)
    return int(any(result[0] != "success" for result in results.values()))


def main_tip():
    return git("ls-remote", "--exit-code", "origin", "refs/heads/main").split()[0]


def check_train_heads(slug, heads):
    for number, expected in heads:
        pr = pull_request(slug, number)
        require_same_repository(pr, number)
        if pr["base"]["ref"] != "main" or pr["head"]["sha"] != expected:
            raise CIError(f"PR #{number} changed during CI. Rebuild the train with the reviewed heads.")
        if pr["auto_merge"]:
            raise CIError(f"Disable auto-merge on PR #{number} before using the train.")


def verify_landed(slug, heads, tested, *, advanced=True):
    """GitHub may take a moment to mark PRs merged after the branch update."""
    update = "main advanced to" if advanced else "main already includes the train at"
    pending = dict(heads)
    unresolved = {}
    for attempt in range(3):
        for number, expected in list(pending.items()):
            try:
                pr = api(f"repos/{slug}/pulls/{number}")
                actual = pr["head"]["sha"]
                if pr["merged"] and actual == expected:
                    pending.pop(number)
                    unresolved.pop(number, None)
                    continue
                unresolved[number] = f"expected merged at {expected}, found {pr['state']} at {actual}"
            except (CIError, KeyError) as error:
                unresolved[number] = f"could not verify on GitHub ({error})"
        if not pending:
            say(f"PASSED: {update} {tested}; all reviewed PR heads verified merged.")
            return 0
        if attempt < 2:
            time.sleep(2)
    say(f"PARTIAL: {update} {tested}; could not verify every reviewed PR head.")
    for number, reason in unresolved.items():
        say(f"  PR #{number}: {reason}")
    return 1


def reviewed_pr(value):
    match = re.fullmatch(r"([1-9][0-9]*)@([0-9a-fA-F]{40})", value)
    if not match:
        raise argparse.ArgumentTypeError("use PR@SHA with the full reviewed commit SHA")
    return int(match[1]), match[2].lower()


def command_train(args):
    root = git("rev-parse", "--show-toplevel")
    slug = repo_slug(args.repo_slug)
    if len({number for number, _ in args.prs}) != len(args.prs):
        raise CIError("List each PR only once.")
    dry = args.dry_run or not args.prs
    if args.benchmark_cache and not dry:
        raise CIError("--benchmark-cache is for a dry run.")
    heads = []
    for number, reviewed in args.prs:
        pr = pull_request(slug, number)
        require_same_repository(pr, number)
        if pr["head"]["sha"] != reviewed:
            raise CIError(f"PR #{number} is at {pr['head']['sha']}; expected reviewed head {reviewed}.")
        if pr["base"]["ref"] != "main":
            raise CIError(f"PR #{number} targets {pr['base']['ref']}, not main.")
        if pr["auto_merge"] and not dry:
            raise CIError(f"Disable auto-merge on PR #{number} before using the train.")
        heads.append((number, pr, reviewed))
    for number, pr, _ in heads:
        fetch_head(root, number, pr)

    invocation = uuid.uuid4().hex[:12]
    while True:
        base = fetch_base(root, "main")
        tested = base
        remaining = []
        for number, pr, head in heads:
            ancestor = run(["git", "merge-base", "--is-ancestor", head, tested], cwd=root, check=False)
            if ancestor.returncode == 1:
                tested = merge_pr(root, base, tested, number, pr, head)
                remaining.append((number, head))
                say(f"  PR #{number} → {short(tested)}")
            elif ancestor.returncode == 0:
                if run(["git", "merge-base", "--is-ancestor", head, base], cwd=root, check=False).returncode == 1:
                    remaining.append((number, head))
                say(f"  PR #{number} is already included in {short(tested)}")
            else:
                raise CIError(f"Could not check ancestry of PR #{number}: {ancestor.stderr.strip()}")

        if not dry and not remaining:
            say(f"Main {short(base)} already includes the requested heads.")
            return verify_landed(slug, args.prs, base, advanced=False)
        jobs, recipes = load_definitions(root, tested)
        say(f"Train {short(tested)} on main {short(base)}" + (" (dry run)" if dry else ""))
        if dry:
            results = run_jobs(root, tested, base, jobs, recipes, args.timeout,
                               action="benchmark" if args.benchmark_cache else "ci")
            return int(any(result[0] != "success" for result in results.values()))

        check_train_heads(slug, remaining)
        pr_heads = [head for _, head in remaining]
        # Publish the tested object so GitHub can accept statuses before updating main.
        ref = f"refs/heads/ci/train/{tested}-{invocation}"
        git("push", "--quiet", "origin", f"{tested}:{ref}", cwd=root)
        try:
            results = run_jobs(root, tested, base, jobs, recipes, args.timeout,
                               pending=lambda name, ident: report(
                                   slug, [tested], name, ("pending", ident, None, None, ()), tested, base))
            for name, result in results.items():
                report(slug, [tested], name, result, tested, base)
            if any(result[0] != "success" for result in results.values()):
                for name, result in results.items():
                    report(slug, pr_heads, name, result, tested, base)
                return 1

            if main_tip() != base:
                say("Main moved during CI. Rebuilding and testing the train on the new tip.")
                continue
            check_train_heads(slug, remaining)
            for name, result in results.items():
                report(slug, pr_heads, name, result, tested, base)
            check_train_heads(slug, remaining)
            # The train descends from base. The lease also detects an update in the
            # interval between reading main and GitHub receiving this fast-forward.
            pushed = run(["git", "push", "origin", f"--force-with-lease=refs/heads/main:{base}",
                          f"{tested}:refs/heads/main"], cwd=root, check=False)
            if pushed.returncode:
                if main_tip() != base:
                    say("Main moved before the push. Rebuilding and testing the train on the new tip.")
                    continue
                raise CIError(f"GitHub rejected train {short(tested)}: {pushed.stderr.strip()}")
            return verify_landed(slug, args.prs, tested)
        finally:
            removed = run(["git", "push", "--quiet", "origin", f":{ref}"], cwd=root, check=False)
            if removed.returncode:
                say(f"Could not remove staging branch {ref}: {removed.stderr.strip()}")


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
    ident = submit(argv, label)
    job = wait_for_jobs({ident}, args.timeout)[ident]
    state, *_ = summarize_job(ident, job, label)
    return 0 if state == "success" else 1


def command_status(args):
    if not args.pr:
        raise CIError("`status` needs --pr N.")
    slug = repo_slug(args.repo_slug)
    pr = api(f"repos/{slug}/pulls/{args.pr}")
    head, base_ref = pr["head"]["sha"], pr["base"]["ref"]
    jobs = list(JOB_NAMES.items())
    names = [name for key, name in jobs if key in resolve_jobs(jobs, args.job)]
    statuses = api(f"repos/{slug}/commits/{head}/statuses?per_page=100")
    checks = api(f"repos/{slug}/commits/{head}/check-runs?per_page=100")["check_runs"]
    root = git("rev-parse", "--show-toplevel")
    base = fetch_base(root, base_ref)
    freshness = {}
    def is_fresh(tested):
        if tested not in freshness:
            freshness[tested] = contains_base(root, base, tested)
        return freshness[tested]

    rows, problems = assess(latest_reports(names, statuses, checks), is_fresh)
    say(f"PR #{args.pr}: head {short(head)}, base {base_ref} at {short(base)}")
    for name, source, report, fresh in rows:
        if report is None:
            say(f"  {name}: no report yet")
            continue
        origin = "local via Xiabo" if source == "xiabo" else "hosted GitHub Actions"
        stamp = report["when"].astimezone().strftime("%H:%M:%S") if report["when"] else ""
        say(f"  {name}: {report['state']:<8} {origin}  {stamp}  {report['detail']}"
            + ("" if fresh or report["state"] != "success" else "  [does not contain the current base]"))
    say("Ready to merge on CI: " + ("yes" if not problems else "no"))
    for problem in problems:
        say(f"  - {problem}")
    return 0 if not problems else 1


def build_parser():
    parser = argparse.ArgumentParser(prog="ci.sh", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    for name, text in (("local", "run the jobs through Xiabo and post commit statuses"),
                       ("status", "show which source last reported each job")):
        item = sub.add_parser(name, help=text)
        target = item.add_mutually_exclusive_group(required=True)
        target.add_argument("--pr", type=int, metavar="N", help="pull request number")
        if name == "local":
            target.add_argument("--rev", metavar="SHA", help="a pushed revision without a PR (statuses go on it)")
            item.add_argument("--worker", help="pin every job to one Xiabo runner")
            item.add_argument("--timeout", type=int, default=10800, help="seconds to wait for Xiabo")
        item.add_argument("--job", action="append", metavar="NAME", help="only this job (key or hosted name); repeatable")
        if name == "local":
            item.add_argument("--dry-run", action="store_true", help="show commands without queueing or posting")
        item.add_argument("--repo-slug", metavar="OWNER/NAME", help="GitHub repository; default from origin")
    item = sub.add_parser("train", help="test a batch of PRs once and fast-forward main")
    item.add_argument("prs", type=reviewed_pr, nargs="*", metavar="PR@SHA", help="reviewed PR heads targeting main, in merge order")
    item.add_argument("--dry-run", action="store_true", help="run both jobs without posting statuses or pushing")
    item.add_argument("--benchmark-cache", action="store_true", help="time one cold and one warm compile within each dry-run job")
    item.add_argument("--timeout", type=int, default=10800, help="seconds to wait for Xiabo")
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
        return {"local": command_local, "train": command_train, "status": command_status, "run": command_run}[args.command](args)
    except CIError as error:
        print(f"ci: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
