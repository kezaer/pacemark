#!/usr/bin/env python3
"""Exercise the live menu bar and verify the publisher's evidence."""
import argparse
from datetime import datetime, timedelta, timezone
import fcntl
import json
import math
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import time

BUNDLE = "org.pacemark.qa.live-smoke"
BAR_APP = "/Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar"
CLICK_SKIP = "Enclosure Bar does not support click_item by bundle ID"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def item_frame(item):
    frame = item.get("frame")
    require(isinstance(frame, dict) and all(
        type(frame.get(key)) in (int, float) and math.isfinite(frame[key])
        for key in ("x", "y", "width", "height")
    ) and min(frame["width"], frame["height"]) > 0, "Enclosure Bar did not report a visible item frame")
    return frame


def bar_cli():
    executable = shutil.which("enclosure-bar") or BAR_APP
    require(os.access(executable, os.X_OK), "Install Enclosure Bar to run the live smoke")
    return executable


def ctl(bar, command, *args, timeout=15):
    result = subprocess.run([bar, "ctl", command, *args], capture_output=True, text=True, timeout=timeout)
    require(result.returncode == 0, f"Enclosure Bar {command} failed: {result.stderr.strip()}")
    value = json.loads(result.stdout)
    require(isinstance(value, dict), f"Enclosure Bar {command} did not return a JSON object")
    return value


def wait_event(events, name, process, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        require(process.poll() is None, f"Pacemark exited before {name} (status {process.returncode})")
        path = events / f"{name}.json"
        if path.exists():
            require(json.loads(path.read_text()) is True, f"Invalid {name} event")
            return
        time.sleep(0.05)
    raise ValueError(f"Pacemark did not report {name} within {timeout}s")


def run(stage, events, out, report):
    bar = bar_cli()
    status = ctl(bar, "status")
    require(status.get("permissions", {}).get("accessibility") is True,
            "Enable Accessibility for Enclosure Bar in System Settings")
    require(not status.get("active_session"), "Another Enclosure Bar session is active")
    commands = {entry["name"]: entry["inputSchema"] for entry in ctl(bar, "--help")["commands"]}
    require("session_id" in commands.get("end_test_session", {}).get("properties", {}),
            "Enclosure Bar needs session-ID cleanup")
    begin = ctl(bar, "test-begin", "--hide", "none", "--show", BUNDLE,
                "--label", "Pacemark live smoke", "--ttl-seconds", "120")
    session = begin.get("session_id")
    require(isinstance(session, str) and session, "Enclosure Bar did not return a session ID")
    process = None
    try:
        require(begin.get("unapplied") == [], f"Enclosure Bar could not apply the session: {begin.get('unapplied')}")
        binary = stage / "Contents/MacOS/Pacemark"
        with (out / "app.log").open("w") as log:
            process = subprocess.Popen([str(binary), "--demo", "menubar", "--qa-live-smoke", str(events)],
                                       stdout=log, stderr=subprocess.STDOUT)
            wait_event(events, "ready", process, 15)
            report["launched"] = True
            item = ctl(bar, "wait_for_item", "--bundle-id", BUNDLE, "--timeout-seconds", "15", timeout=20)
            report["item"] = item_frame(item)
            print("Pacemark launched and Enclosure Bar found its status item", flush=True)
            if "bundle_id" not in commands.get("click_item", {}).get("properties", {}):
                report["clickSkipped"] = CLICK_SKIP
                print(f"Warning: skipping popover clicks. {CLICK_SKIP}.", file=sys.stderr, flush=True)
                return
            ctl(bar, "click_item", "--bundle-id", BUNDLE)
            wait_event(events, "opened", process, 10)
            report["opened"] = True
            ctl(bar, "click_item", "--bundle-id", BUNDLE)
            wait_event(events, "closed", process, 10)
            report["closed"] = True
    finally:
        try:
            if process is not None and process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        finally:
            report["sessionEnd"] = ctl(bar, "test-end", "--session-id", session)
            require(restored(report["sessionEnd"]), f"Enclosure Bar did not restore the session: {report['sessionEnd']}")


def restored(result):
    return isinstance(result, dict) and result.get("active") is False and result.get("unrestored") == []


def check_evidence(report):
    require(report.get("errors") == [], "The smoke reported errors")
    require(report.get("launched") is True, "The app did not launch")
    item_frame({"frame": report.get("item")})
    if "clickSkipped" in report:
        require(report["clickSkipped"] == CLICK_SKIP and "opened" not in report and "closed" not in report,
                "The popover click evidence conflicts with the skip reason")
    else:
        require(report.get("opened") is True, "The popover did not open")
        require(report.get("closed") is True, "The popover did not close")
    require(restored(report.get("sessionEnd")), "Enclosure Bar did not restore the session")


def mac_build():
    return subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], text=True).strip()


def verify(path, sha, version, build, macos_build, now):
    report = json.loads(Path(path).read_text())
    require(report.get("schema") == 3, "Unsupported smoke report")
    require(report.get("sha") == sha, "The smoke report uses a different commit")
    require(report.get("version") == version and report.get("build") == build,
            "The smoke report uses a different version or build")
    require(report.get("macOSBuild") == macos_build, "The smoke report uses a different macOS build")
    timestamp = datetime.strptime(report["timestamp"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    require(timedelta(0) <= now - timestamp <= timedelta(hours=24), "The smoke report is expired or future-dated")
    require(report.get("passed") is True, "The smoke report did not pass")
    check_evidence(report)


def interrupted(_signal, _frame):
    raise KeyboardInterrupt


def record(stage, events, out, sha):
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(sig, interrupted)
    with (stage / "Contents/Info.plist").open("rb") as source:
        plist = plistlib.load(source)
    report = {"schema": 3, "sha": sha, "errors": [], "macOSBuild": mac_build(),
              "version": plist["CFBundleShortVersionString"], "build": plist["CFBundleVersion"]}
    try:
        run(stage, events, out, report)
        check_evidence(report)
    except (ValueError, OSError, subprocess.SubprocessError, KeyboardInterrupt, KeyError) as error:
        report["errors"].append(str(error) or type(error).__name__)
    report["timestamp"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    report["passed"] = report["errors"] == []
    temp = out / "report.json"
    temp.write_text(json.dumps(report, indent=2) + "\n")
    destination = out.parent / "report.json"
    os.replace(temp, destination)
    for error in report["errors"]:
        print(f"Live smoke failed: {error}", file=sys.stderr)
    print(f"Live smoke report: {destination}")
    return 0 if report["passed"] else 1


def main(args):
    if args[0] == "--lock-run":
        _, script, *options = args
        fd = os.open("/Applications", os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("Another live smoke owns the staging path")
        if fd != 9:
            os.dup2(fd, 9, inheritable=True)
            os.close(fd)
        else:
            os.set_inheritable(fd, True)
        os.execv(script, [script, "--locked", *options])
    if args[0] == "--verify":
        parser = argparse.ArgumentParser()
        parser.add_argument("report")
        parser.add_argument("sha")
        parser.add_argument("version")
        parser.add_argument("build")
        parser.add_argument("--macos-build", default=mac_build() if sys.platform == "darwin" else "")
        opts = parser.parse_args(args[1:])
        try:
            verify(opts.report, opts.sha, opts.version, opts.build, opts.macos_build, datetime.now(timezone.utc))
        except (ValueError, OSError, TypeError, AttributeError, KeyError) as error:
            sys.exit(f"Live smoke verification failed ({opts.report}): {error}")
        print(f"Live smoke passed for {opts.version} ({opts.build}) at {opts.sha}")
        return 0
    stage, events, out, sha = args
    return record(Path(stage), Path(events), Path(out), sha)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
