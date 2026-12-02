"""Drive the app's file handshake, capture the main menu bar, and grade the evidence."""

import argparse
from datetime import datetime, timedelta, timezone
import fcntl
import json
import math
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import time


def read_event(path, process, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            return json.loads(path.read_text())
        if process.poll() is not None:
            raise RuntimeError(f"Demo exited with status {process.returncode}.")
        time.sleep(0.05)
    raise RuntimeError(f"Timed out waiting for {path.name}.")


def strip(ready):
    item = ready.get("item")
    if not item:
        raise RuntimeError("The demo did not find its native menu-bar item on the main display.")
    screen = ready["screen"]
    # Leave enough room for a clamped callout and its shadow on either side of the item.
    left = max(0, math.floor(item["x"] - screen["x"] - 460))
    right = min(int(screen["width"]), math.ceil(item["x"] + item["width"] - screen["x"] + 460))
    return (left, 0, right - left, 180)


def screenshot(region, path):
    subprocess.run(
        ["/usr/sbin/screencapture", "-x", "-R" + ",".join(map(str, region)), str(path)],
        check=True, timeout=5,
    )
    if not path.is_file():
        raise RuntimeError("screencapture did not produce an image.")


def panel_position(ready, presentation):
    if presentation["display"] != ready["mainDisplay"]:
        raise RuntimeError("The callout used a display other than the main display.")
    anchor, screen, item = (presentation["anchor"], ready["screen"], presentation["item"])
    panel = presentation["panel"]
    anchor_top = anchor["y"] + anchor["height"]
    panel_top = panel["y"] + panel["height"]
    if not (0 < item["y"] - anchor_top <= 32 and 0 < item["y"] - panel_top <= 32 and
            abs(panel_top - anchor_top) <= 8 and
            item["x"] - 2 <= presentation["caretX"] <= item["x"] + item["width"] + 2 and
            panel["x"] <= anchor["x"] + 1 and
            panel["x"] + panel["width"] >= anchor["x"] + anchor["width"] - 1):
        raise RuntimeError("The reported panel was not anchored beneath the native item.")

    return anchor, screen, panel_top


def pixel_evidence(baseline, capture, region, ready, presentation):
    anchor, screen, panel_top = panel_position(ready, presentation)
    width, height = map(int, subprocess.check_output(
        ["magick", "identify", "-quiet", "-format", "%w %h", str(capture)], timeout=5, text=True,
    ).split())
    scale_x, scale_y = width / region[2], height / region[3]
    x = (anchor["x"] - screen["x"] - region[0]) * scale_x
    y = (screen["y"] + screen["height"] - panel_top - region[1]) * scale_y
    # Sample the panel slab inside its rounded corners. Ignore the caret and shadow.
    inset_x, inset_y = 12 * scale_x, 12 * scale_y
    dimensions = (int(anchor["width"] * scale_x - 2 * inset_x),
                  int(anchor["height"] * scale_y - 2 * inset_y))
    origin = (round(x + inset_x), round(y + inset_y))
    if not (min(dimensions) > 0 and min(origin) >= 0 and
            origin[0] + dimensions[0] <= width and origin[1] + dimensions[1] <= height):
        raise RuntimeError("The reported panel was outside the menu-bar capture.")

    geometry = f"{dimensions[0]}x{dimensions[1]}+{origin[0]}+{origin[1]}"
    pixels = []
    for path in (baseline, capture):
        pixels.append(subprocess.check_output(
            ["magick", "-quiet", str(path), "-crop", geometry, "+repage", "-alpha", "off", "-depth", "8", "rgb:-"],
            timeout=5,
        ))
    before, after = pixels
    count = dimensions[0] * dimensions[1]
    if len(before) != count * 3 or len(after) != count * 3:
        raise RuntimeError("Captured image dimensions changed.")
    changed = sum(any(abs(before[i + c] - after[i + c]) >= 20 for c in range(3))
                  for i in range(0, len(after), 3))
    fraction = round(changed / count, 4)
    if fraction < 0.12:
        raise RuntimeError(f"Only {fraction:.1%} of the callout slab changed from baseline.")
    return fraction


def stop(process):
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def run(stage, events, out, report):
    binary = stage / "Contents/MacOS/Pacemark"
    predicate = (
        'subsystem == "com.kezaer.pacemark" AND category == "callout" AND '
        f'processImagePath == "{binary}"'
    )
    with (out / "callout.log").open("w") as logs, (out / "app.log").open("w") as app_logs:
        log = subprocess.Popen(
            ["/usr/bin/log", "stream", "--style", "compact", "--level", "debug", "--predicate", predicate],
            stdout=logs, stderr=subprocess.STDOUT,
        )
        try:
            process = subprocess.Popen(
                [str(binary), "--demo", "menubar", "--qa-live-smoke", str(events)],
                stdout=app_logs, stderr=subprocess.STDOUT,
            )
            try:
                collect(events, out, process, report)
            finally:
                stop(process)
        finally:
            stop(log)

    logs_path = out / "callout.log"
    decisions = logs_path.read_text()
    report["logs"] = {
        "file": f"{out.name}/{logs_path.name}",
        "livePosts": decisions.count("Live post: configured=true, enabled=true"),
        "orderedLivePanels": decisions.count("Ordered panel: example=false"),
        "orderedExamples": decisions.count("Ordered panel: example=true"),
        "startedExamples": "Start examples: configured=true" in decisions,
    }


def collect(events, out, process, report):
    account_checks = read_event(events / "accounts.json", process, 20)
    report.update(account_checks)
    examples = account_checks["expectedExamples"]
    pending_grades = []

    def baseline(name):
        try:
            ready = read_event(events / f"{name}.ready.json", process, 25)
            region = strip(ready)
            path = out / f"{name}-baseline.png"
            screenshot(region, path)
            if path.stat().st_size == 0:
                raise RuntimeError("Empty baseline capture.")
            report["baselines"][name] = {
                "screenshot": f"{out.name}/{path.name}", "region": list(region), "observed": ready,
            }
            return ready, region, path
        except (RuntimeError, subprocess.SubprocessError) as error:
            report["errors"].append(f"{name} baseline: {error}")
            return None
        finally:
            (events / f"{name}.captured").touch()

    def presentation(file, identifier, base, settings=False, timeout=15):
        record = {"passed": False, "identifier": identifier}
        report["presentations"][file] = record
        try:
            observed = read_event(events / f"{file}.presentation.json", process, timeout)
            record["observed"] = observed
            if not observed or observed["identifier"] != identifier or observed["settingsFrontmost"] != settings:
                raise RuntimeError("The app did not observe the expected visible callout and Settings state.")
            if base is None:
                raise RuntimeError("No matching baseline capture.")
            ready, region, before = base
            path = out / f"{file}.png"
            screenshot(region, path)
            record["screenshot"] = f"{out.name}/{path.name}"
            record["baseline"] = f"{out.name}/{before.name}"
            pending_grades.append((record, before, path, region, ready, observed))
        except (RuntimeError, subprocess.SubprocessError) as error:
            record["error"] = str(error)
        finally:
            (events / f"{file}.captured").touch()
        return record.get("observed") is not None

    inactive = baseline("inactive")
    presentation("live-alert", "live-alert", inactive)
    for index, identifier in enumerate(examples):
        if not presentation(f"example-{index}", identifier, inactive):
            break
    settings = baseline("settings")
    presentation("settings-alert", "settings-alert", settings, settings=True)
    report["expiringResetRows"] = read_event(events / "expiring-resets.json", process, 5)
    report["appFinished"] = read_event(events / "finished.json", process, 5) is True
    # Acknowledge each capture in its finally block, then grade after playback so
    # ImageMagick can't make the runner miss the following example.
    for record, before, path, region, ready, observed in pending_grades:
        try:
            record["changedPixelFraction"] = pixel_evidence(before, path, region, ready, observed)
            record["passed"] = True
        except (RuntimeError, subprocess.SubprocessError) as error:
            record["error"] = str(error)


# The hosted Swift tests compare this roster with MenuBarCalloutExample.all.
def example_ids():
    return json.loads(Path(__file__).with_name("live-smoke-examples.json").read_text())


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def number(value):
    return type(value) in (int, float) and math.isfinite(value)


def rectangle(value):
    return (
        isinstance(value, dict)
        and all(number(value.get(field)) for field in ("x", "y", "width", "height"))
        and min(value["width"], value["height"]) > 0
    )


def capture_path(value, filename):
    return isinstance(value, str) and bool(re.fullmatch(r"run\.[A-Za-z0-9]+/" + re.escape(filename), value))


def check_evidence(report):
    require(report.get("errors") == [], "errors must be present and empty")
    require(report.get("appFinished") is True, "the app did not finish the scenarios")
    chips = report.get("resetChips", {})
    require(chips.keys() == {"owned", "shadow", "folder"} and all(value is True for value in chips.values()),
            "the three reset chips must be enabled")
    logins = report.get("t3Logins", {})
    require(logins.keys() == {"100", "200", "Local"}
            and logins["100"] is False and logins["200"] is True and logins["Local"] is False,
            "the T3 logins must be listed with their expected enabled and disabled states")
    require(report.get("cliMergedInto100") is True, "the CLI must merge into the matching T3 login")
    require(report.get("localAvailableAndUntracked") is True, "signed-out Local must be available and untracked")
    expiring_rows = report.get("expiringResetRows")
    require(isinstance(expiring_rows, list) and all(isinstance(row, str) for row in expiring_rows)
            and "100 (T3 Code)" in expiring_rows,
            "the Expiring Resets pane did not show the T3 login")
    examples = example_ids()
    require(report.get("expectedExamples") == examples, "the app did not report the full example roster")
    planned = {"live-alert": "live-alert", "settings-alert": "settings-alert"}
    planned.update({f"example-{index}": name for index, name in enumerate(examples)})
    baselines = report.get("baselines", {})
    require(baselines.keys() == {"inactive", "settings"}, "inactive and Settings baselines are required")
    for key, baseline in baselines.items():
        ready = baseline["observed"]
        display = ready["mainDisplay"]
        require(type(display) is int and display > 0
                and rectangle(ready["screen"]) and rectangle(ready["item"]),
                f"{key} baseline has invalid display geometry")
        require(isinstance(baseline["region"], list) and all(type(x) is int for x in baseline["region"])
                and baseline["region"] == list(strip(ready))
                and capture_path(baseline["screenshot"], f"{key}-baseline.png"),
                f"{key} baseline has an invalid capture region or path")
    presentations = report.get("presentations", {})
    require(presentations.keys() == planned.keys(), "one or more presentations are missing")
    for key, record in presentations.items():
        require(record["passed"] is True, f"{key} did not pass")
        observed = record["observed"]
        in_settings = key == "settings-alert"
        baseline = baselines["settings" if in_settings else "inactive"]
        require(record["identifier"] == planned[key] and observed["identifier"] == planned[key]
                and observed["settingsFrontmost"] is in_settings, f"{key} has the wrong alert or Settings state")
        require(type(observed["display"]) is int and observed["display"] > 0
                and all(rectangle(observed.get(name)) for name in ("item", "anchor", "panel"))
                and number(observed["caretX"]), f"{key} has invalid panel geometry")
        panel_position(baseline["observed"], observed)
        fraction = record["changedPixelFraction"]
        require(number(fraction) and 0.12 <= fraction <= 1, f"{key} has invalid pixel evidence")
        require(record["baseline"] == baseline["screenshot"] and capture_path(record["screenshot"], f"{key}.png")
                and record["screenshot"].split("/")[0] == baseline["screenshot"].split("/")[0],
                f"{key} has an invalid capture path")
    logs = report.get("logs", {})
    require(logs.get("startedExamples") is True and capture_path(logs.get("file"), "callout.log"),
            "the callout log does not show example playback")
    for key, minimum in (("livePosts", 2), ("orderedLivePanels", 2), ("orderedExamples", len(examples))):
        value = logs.get(key)
        require(type(value) is int and value >= minimum, f"the callout log has insufficient {key}")


def mac_version(option):
    return subprocess.check_output(["/usr/bin/sw_vers", option], text=True).strip()


def project_build(path):
    versions = re.findall(r"^\s*CURRENT_PROJECT_VERSION:\s*([1-9][0-9]*)\s*$", Path(path).read_text(), re.M)
    require(len(versions) == 1, "the tagged project needs one app build number")
    return versions[0]


def verify(path, sha, macos_build, app_build, now):
    try:
        report = json.loads(Path(path).read_text())
        require(isinstance(report, dict), "the report must be a JSON object")
        require(type(report.get("version")) is int and report["version"] == 2, "unsupported report version")
        require(report.get("sha") == sha, "the report SHA differs from the release SHA")
        require(report.get("passed") is True, "the report did not pass")
        require(re.fullmatch(r"\d+\.\d+(?:\.\d+)?", report.get("macOS", "")), "invalid macOS version")
        require(re.fullmatch(r"[0-9]+[A-Z][0-9]+[a-z]?", macos_build),
                "no approved macOS build was supplied")
        require(report.get("macOSBuild") == macos_build, "the report uses a different macOS build")
        require(report.get("appBuild") == app_build, "the report uses a different app build")
        timestamp = report.get("timestamp")
        require(isinstance(timestamp, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", timestamp),
                "the report needs a UTC timestamp")
        captured_at = datetime.strptime(timestamp, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        require(timedelta(0) <= now - captured_at <= timedelta(hours=24),
                "the report must be no more than 24 hours old and cannot be dated in the future")
        check_evidence(report)
    except (OSError, ValueError, TypeError, AttributeError, KeyError, RuntimeError, OverflowError) as error:
        print(f"Live smoke verification failed ({path}): {error}", file=sys.stderr)
        return False
    return True


def release_gate(args, now):
    if verify(args.report, args.sha, args.macos_build, project_build(args.project), now):
        print(f"Live smoke passed for {args.tag} at {args.sha}")
        return True
    reason = os.environ.get("PACEMARK_LIVE_SMOKE_OVERRIDE_REASON", "")
    if not reason.strip() or any(ord(character) < 32 or ord(character) == 127 for character in reason):
        print("Publishing requires a passing report or a one-line override reason.", file=sys.stderr)
        return False
    entry = f"LIVE SMOKE OVERRIDE {now.strftime('%Y-%m-%dT%H:%M:%SZ')} {args.tag} {args.sha}: {reason}"
    print(entry, file=sys.stderr)
    for path in (args.override_log, args.summary):
        if path:
            with Path(path).open("a") as output:
                print(entry, file=output)
    return True


def lock_run(script):
    # The stage is system-wide. Keep an advisory lock on its parent across shell exec,
    # without a separate lock file that could be left behind after an interrupted run.
    fd = os.open("/Applications", os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("Another live smoke owns the staging path.")
    if fd == 9:
        os.set_inheritable(fd, True)
    else:
        os.dup2(fd, 9, inheritable=True)
        os.close(fd)
    os.execv(script, [script, "--locked"])


def interrupted(_signal, _frame):
    raise KeyboardInterrupt


def record_run(stage, events, out, sha):
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(sig, interrupted)
    with (stage / "Contents/Info.plist").open("rb") as info:
        app_build = plistlib.load(info)["CFBundleVersion"]
    report = {
        "version": 2, "sha": sha, "presentations": {}, "baselines": {}, "errors": [],
        "macOS": mac_version("-productVersion"), "macOSBuild": mac_version("-buildVersion"), "appBuild": app_build,
    }
    destination = out.parent / "report.json"
    try:
        run(stage, events, out, report)
        check_evidence(report)
    except (RuntimeError, OSError, subprocess.SubprocessError, KeyboardInterrupt,
            ValueError, TypeError, AttributeError, KeyError, OverflowError) as error:
        report["errors"].append(str(error) or type(error).__name__)
    report["timestamp"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    report["passed"] = not report["errors"]
    temp = out / "report.json"
    temp.write_text(json.dumps(report, indent=2) + "\n")
    os.replace(temp, destination)
    print(f"Live smoke {'passed' if report['passed'] else 'failed'}: {destination}")
    return report["passed"]


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "--lock-run":
        lock_run(sys.argv[2])
    if mode in ("--verify", "--gate"):
        parser = argparse.ArgumentParser()
        parser.add_argument("report")
        parser.add_argument("sha")
        parser.add_argument("--macos-build", default=mac_version("-buildVersion") if sys.platform == "darwin" else "")
        parser.add_argument("--project", default="project.yml")
        if mode == "--gate":
            parser.add_argument("--tag", required=True)
            parser.add_argument("--override-log")
            parser.add_argument("--summary")
        args = parser.parse_args(sys.argv[2:])
        now = datetime.now(timezone.utc)
        try:
            if mode == "--gate":
                valid = release_gate(args, now)
            else:
                valid = verify(args.report, args.sha, args.macos_build, project_build(args.project), now)
        except (OSError, ValueError) as error:
            sys.exit(f"Live smoke verification failed: {error}")
        sys.exit(0 if valid else 1)
    stage, events, out = map(Path, sys.argv[1:4])
    sys.exit(0 if record_run(stage, events, out, sys.argv[4]) else 1)
