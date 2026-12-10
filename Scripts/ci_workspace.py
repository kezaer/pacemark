#!/usr/bin/env python3
"""Run a Pacemark CI command at a stable path on each Xiabo worker."""
import fcntl
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def checked(*argv, cwd=None):
    return subprocess.check_output(argv, cwd=cwd, text=True).strip()


def workspace(job, base, action, args, root, lock_fd):
    source = Path.cwd()
    rev = checked("git", "rev-parse", "HEAD")
    if not base:
        # recipes invoked directly may have a shallow checkout without the remote ref.
        base = checked("git", "rev-parse", "--verify", "HEAD^1")
    path = root / job
    path.mkdir(exist_ok=True)
    git = ["git", "-C", str(path)]
    if not (path / ".git").exists():
        checked(*git, "init", "--quiet")
    checked(*git, "fetch", "--quiet", "--no-tags", str(source), rev, base)
    # Key caches by toolchain and inputs whose artifacts SwiftPM/Xcode reuse
    # outside the ordinary compile graph (including the downloaded Sparkle archive).
    inputs = ["Package.swift", "Package.resolved"]
    if job == "mac-app-tests":
        inputs += ["Scripts/build-app.sh"]
    signature = "\n".join((
        checked("xcodebuild", "-version"),
        checked("xcrun", "--show-sdk-path"),
        checked("git", "ls-tree", rev, "--", *inputs),
    ))
    cache_key = root / f"{job}.inputs"
    exclusions = [arg for path in (".build/", ".xcode-derived/", "Tools/PacemarkQA/.build/")
                  for arg in ("-e", path)]
    keep = cache_key.exists() and cache_key.read_text() == signature and action != "benchmark"
    cache_key.unlink(missing_ok=True)
    print(f"CI workspace {job}: {'warm' if keep else 'cold'} ({rev[:7]})", flush=True)
    checked(*git, "checkout", "--quiet", "--detach", "--force", rev)
    checked(*git, "clean", "-ffdx", *(exclusions if keep else []))

    with tempfile.TemporaryDirectory(prefix="pacemark-ci-") as temp:
        env = dict(os.environ, RUNNER_TEMP=temp, GITHUB_STEP_SUMMARY=f"{temp}/summary",
                   PACEMARK_CI_BASE=base, PACEMARK_SHARED_TEST_MACHINE="1", CI="true")
        def invoke(argv):
            subprocess.run(argv, cwd=path, env=env, pass_fds=(lock_fd,), check=True)

        if action == "benchmark":
            compile_app = ["Scripts/build-app.sh", "--deps-only"]
            compile_tests = ["Scripts/test-mac-app.sh", "--build-for-testing"]
            build = [["swift", "build"]] if job == "swift-package" else [compile_app, compile_tests]
            for label in ("cold", "warm"):
                if label == "warm":
                    checked(*git, "checkout", "--quiet", "--detach", "--force", rev)
                    checked(*git, "clean", "-ffdx", *exclusions)
                started = time.monotonic()
                for command in build:
                    invoke(command)
                print(f"CI cache benchmark {job} {label}: {time.monotonic() - started:.1f}s", flush=True)

        if action == "precheck":
            invoke(["python3", "-B", "Scripts/precheck.py", "--worker", job, *args])
        else:
            invoke(["ruby", "Scripts/ci_steps.rb", job])
    cache_key.write_text(signature)


def main():
    argv = sys.argv[1:]
    job = argv[0] if argv else ""
    base = argv[1] if len(argv) > 1 else ""
    action = argv[2] if len(argv) > 2 else "ci"
    args = argv[3:]
    if job not in {"swift-package", "mac-app-tests"}:
        raise SystemExit(f"Unknown CI job: {job}")
    if action not in {"ci", "benchmark", "precheck"}:
        raise SystemExit(f"Unknown CI action: {action}")
    root = Path.home() / "Library/Caches/pacemark-ci/ws"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (root / f"{job}.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"Waiting for CI workspace {job}", flush=True)
            fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            workspace(job, base, action, args, root, lock.fileno())
        except subprocess.CalledProcessError as error:
            if error.output:
                print(error.output, file=sys.stderr)
            return error.returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
