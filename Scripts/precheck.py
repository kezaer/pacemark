#!/usr/bin/env python3
"""Check a committed diff and queue only the matching test suites."""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import time

import ci_tool as ci

CORE_TESTS = Path("Tests/PacemarkCoreTests")
APP_TESTS = Path("Tests/PacemarkAppTests")
APP_SOURCES = (Path("Sources/PacemarkApp"), Path("Sources/PacemarkSharedUI"))
TOP_LEVEL_TEST = re.compile(r"^@(?:[^\n]*?@)?Test\b", re.MULTILINE)
SUITE = re.compile(r"^(?:@\w+(?:\([^\n]*?\))?\s+)?(?:public |internal |final )*"
                   r"(?:struct|class|enum)\s+(\w+Tests)\b", re.MULTILINE)


def suites_for(test_root, changed, source_roots):
    """Return named suites, or None when the whole target is needed."""
    source_paths = [path for path in changed if path.suffix == ".swift"
                    and any(path.is_relative_to(root) for root in source_roots)]
    edited = {path for path in changed if path.is_relative_to(test_root)}
    if not (source_paths or edited):
        return []
    if any(not path.is_file() or path.suffix != ".swift" for path in edited):
        return None

    patterns = {path.stem: re.compile(rf"\b{re.escape(path.stem)}\b") for path in source_paths}
    matched = set()
    selected = set()
    for path in test_root.rglob("*.swift"):
        text = path.read_text()
        references = {stem for stem, pattern in patterns.items() if pattern.search(text)}
        if path not in edited and not references:
            continue
        names = SUITE.findall(text)
        if not names or TOP_LEVEL_TEST.search(text):
            return None
        matched.update(references)
        selected.update(names)
    return sorted(selected) if matched == patterns.keys() else None


def plan(changed):
    app = any(path.is_relative_to(root) for path in changed for root in (*APP_SOURCES, APP_TESTS))
    jobs = {"swift-package": suites_for(CORE_TESTS, changed, (Path("Sources/PacemarkCore"),))}
    if app:
        jobs["mac-app-tests"] = suites_for(APP_TESTS, changed, APP_SOURCES)
    return jobs


def worker(job, suites, all_suites=False):
    def run(*argv):
        subprocess.run(argv, check=True)
    if job == "swift-package":
        run("swift", "build")
        if all_suites:
            run("Scripts/check-test-preferences.sh", "swift", "test", "--parallel")
        elif suites:
            pattern = "|".join(rf"\b{re.escape(name)}\b" for name in suites)
            run("Scripts/check-test-preferences.sh", "swift", "test", "--filter", pattern, "--no-parallel")
        return
    run("Scripts/build-app.sh", "--deps-only")
    if all_suites:
        run("Scripts/test-mac-app.sh")
    elif suites:
        run("Scripts/test-mac-app.sh", *(f"-only-testing:PacemarkAppTests/{name}" for name in suites))
    else:
        run("Scripts/test-mac-app.sh", "--build-for-testing")


def precheck(timeout):
    root = ci.git("rev-parse", "--show-toplevel")
    if ci.git("status", "--porcelain"):
        raise ci.CIError("Commit the changes to test first. Xiabo only tests the committed revision.")
    main = ci.fetch_base(root, "main")
    rev = ci.git("rev-parse", "HEAD")
    base = ci.git("merge-base", main, rev)
    paths = ci.run(["git", "diff", "--name-only", "--no-renames", "-z", base, rev]).stdout
    jobs = plan([Path(path) for path in paths.split("\0") if path])
    _, recipes = ci.load_definitions(root, rev)
    subprocess.run(["Scripts/ci-checks.sh", base], check=True)
    submitted = {}
    for job, suites in jobs.items():
        selection = "whole test target" if suites is None else ", ".join(suites) or "build only"
        ci.say(f"{job}: {selection}")
        argv = ci.job_command(root, rev, job, recipes[job], base, "precheck", suites if suites is not None else ["--all"])
        submitted[job] = ci.submit(argv, job)
    finished = ci.wait_for_jobs(set(submitted.values()), timeout)
    results = [ci.summarize_job(ident, finished[ident], job) for job, ident in submitted.items()]
    return 1 if any(result[0] != "success" for result in results) else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--timeout", type=int, default=10800, help="seconds to wait for Xiabo")
    parser.add_argument("--worker", choices=ci.JOB_NAMES, help=argparse.SUPPRESS)
    parser.add_argument("--all", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("suites", nargs="*", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.worker:
        worker(args.worker, args.suites, args.all)
        return 0
    started = time.monotonic()
    status = 1
    try:
        status = precheck(args.timeout)
    except (ci.CIError, subprocess.CalledProcessError) as error:
        print(f"precheck: {error}", file=sys.stderr)
    finally:
        ci.say(f"Precheck {'FAIL' if status else 'PASS'} ({ci.duration(time.monotonic() - started)})")
    return status


if __name__ == "__main__":
    sys.exit(main())
