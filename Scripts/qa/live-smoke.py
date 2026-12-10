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
import shutil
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


SMOKE_BUNDLE = "org.pacemark.qa.live-smoke"
SKIP_MENU_BAR = "PACEMARK_LIVE_SMOKE_SKIP_MENU_BAR"
ENCLOSURE_BAR_APP = "/Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar"
ENCLOSURE_BAR_BUNDLE = "io.github.kezaer.enclosure-bar"


def ctl_output(text):
    """Parse one `enclosure-bar ctl` result: a single JSON object on stdout."""
    try:
        value = json.loads(text)
    except ValueError as error:
        raise RuntimeError(f"Enclosure Bar printed invalid JSON: {error}") from None
    if not isinstance(value, dict):
        raise RuntimeError("Enclosure Bar printed something other than a JSON object.")
    return value


def item_frame(found):
    frame = found.get("frame")
    if not rectangle(frame):
        raise RuntimeError("Enclosure Bar did not report a frame for the menu bar item.")
    return {key: frame[key] for key in ("x", "y", "width", "height")}


def item_centre(frame):
    """The click point for an item frame, in Quartz points (top-left origin)."""
    return (frame["x"] + frame["width"] / 2, frame["y"] + frame["height"] / 2)


def session_restored(end):
    """The session ended and every item is back. Enclosure Bar 1.3.5 reports its own icon as
    "original slot unavailable" even when the session hid nothing, so only that entry is
    tolerated; the report keeps it."""
    if not isinstance(end, dict) or end.get("active") is not False:
        return False
    unrestored = end.get("unrestored")
    return isinstance(unrestored, list) and all(
        isinstance(entry, str) and entry.startswith(ENCLOSURE_BAR_BUNDLE + ":") for entry in unrestored)


def popover_region(opened):
    """The popover's AppKit frame (bottom-left origin) as a screencapture region."""
    frame, height = opened["frame"], opened["primaryScreenHeight"]
    region = [round(frame["x"]), round(height - frame["y"] - frame["height"]),
              round(frame["width"]), round(frame["height"])]
    if region[2] <= 0 or region[3] <= 0:
        raise RuntimeError("The popover reported an empty frame.")
    return region


def label_shown(label, texts):
    return any(label in text for text in texts)


def enclosure_bar():
    for candidate in (shutil.which("enclosure-bar"), ENCLOSURE_BAR_APP):
        if candidate and os.access(candidate, os.X_OK):
            return candidate
    raise RuntimeError(
        "Enclosure Bar is not installed. Install it with `brew install --cask kezaer/tap/enclosure-bar`, "
        "or run Scripts/qa/live-smoke.sh --skip-menu-bar.")


def ctl(bar, *args, timeout=60):
    result = subprocess.run([bar, "ctl", *args], capture_output=True, text=True, timeout=timeout, check=False)
    if result.returncode != 0:
        raise RuntimeError(f"enclosure-bar ctl {args[0]} failed: {result.stderr.strip() or result.returncode}")
    return ctl_output(result.stdout)


def end_session(bar, session_id):
    # Pass our own session ID so another owner's session is never ended.
    end = {}
    for _ in range(3):
        try:
            end = ctl(bar, "test-end", "--session-id", session_id)
        except (RuntimeError, subprocess.SubprocessError) as error:
            end = {"error": str(error)}
        if end.get("active") is False:
            break
        time.sleep(1)
    return end


def build_click_tool(events):
    tool = events / "menubar-click"
    source = Path(__file__).with_name("menubar-click.swift")
    result = subprocess.run(["/usr/bin/xcrun", "swiftc", "-O", "-o", str(tool), str(source)],
                            capture_output=True, text=True, timeout=300, check=False)
    if result.returncode != 0:
        raise RuntimeError(f"Could not build the click helper: {result.stderr.strip()[-400:]}")
    return tool


def click(tool, point):
    result = subprocess.run([str(tool), f"{point[0]:.1f}", f"{point[1]:.1f}"],
                            capture_output=True, text=True, timeout=10, check=False)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or f"The click helper exited with {result.returncode}.")


def menu_bar(events, out, process, report, skip_reason, click_tool):
    """Open and close the popover from Pacemark's own status item through Enclosure Bar.

    Enclosure Bar keeps the item visible for the length of one test session; the session
    always ends here, with our ID, so the owner's menu bar comes back as it was.
    """
    record = {}
    report["menuBar"] = record
    try:
        expected = read_event(events / "popover.ready.json", process, 15)["expectedLabels"]
        if skip_reason:
            record["skipped"] = skip_reason
            return
        bar = enclosure_bar()
        status = ctl(bar, "status")
        if status.get("permissions", {}).get("accessibility") is not True:
            raise RuntimeError(
                "Enclosure Bar needs Accessibility. Enable Enclosure Bar under System Settings > "
                "Privacy & Security > Accessibility, or run Scripts/qa/live-smoke.sh --skip-menu-bar.")
        active = status.get("active_session")
        if active:
            label = active.get("label", "unlabelled") if isinstance(active, dict) else "unlabelled"
            record["skipped"] = f"Another Enclosure Bar session ({label}) was active and was left alone."
            return
        if isinstance(click_tool, Exception):
            raise click_tool
        record.update(passed=False, expectedLabels=expected)
        session = None
        try:
            # Hide nothing: with "all", Enclosure Bar also hid its own icon and couldn't put it
            # back in its original slot. keep_visible plus wait_for_item reveals the item if needed.
            begin = ctl(bar, "test-begin", "--hide", "none", "--show", SMOKE_BUNDLE,
                        "--label", "Pacemark live smoke", "--ttl-seconds", "300")
            session = begin.get("session_id")
            if not isinstance(session, str) or not session:
                raise RuntimeError("Enclosure Bar did not return a session ID.")
            if begin.get("unapplied") != []:
                raise RuntimeError(f"Enclosure Bar could not apply: {begin.get('unapplied')}")
            frame = item_frame(ctl(bar, "wait_for_item", "--bundle-id", SMOKE_BUNDLE, "--timeout-seconds", "20"))
            record["item"] = frame
            point = item_centre(frame)
            click(click_tool, point)
            opened = read_event(events / "popover.open.json", process, 65)
            if not opened:
                raise RuntimeError("Clicking the menu bar item did not open the popover.")
            record["observed"] = opened
            region = popover_region(opened)
            path = out / "popover.png"
            try:
                screenshot(region, path)
            finally:
                (events / "popover.captured").touch()
            record["region"], record["screenshot"] = region, f"{out.name}/{path.name}"
            click(click_tool, point)
            record["closed"] = read_event(events / "popover.closed.json", process, 20) is True
            if not record["closed"]:
                raise RuntimeError("A second click did not close the popover.")
            missing = [label for label in expected if not label_shown(label, opened["texts"])]
            if missing:
                raise RuntimeError(f"The popover did not show {', '.join(missing)}.")
            record["passed"] = True
        finally:
            if session:
                record["sessionEnd"] = end_session(bar, session)
                if not session_restored(record["sessionEnd"]):
                    report["errors"].append(f"menu bar: Enclosure Bar did not restore the menu bar: "
                                            f"{record['sessionEnd']}")
    except (RuntimeError, OSError, subprocess.SubprocessError, KeyError, TypeError) as error:
        record["error"] = str(error)
        report["errors"].append(f"menu bar: {error}")
    finally:
        # Releases the app from any wait in its popover step.
        (events / "popover.skip").touch()


def stop(process):
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def run(stage, events, out, report, skip_reason=None):
    binary = stage / "Contents/MacOS/Pacemark"
    click_tool = None
    if not skip_reason:
        try:
            click_tool = build_click_tool(events)
        except (RuntimeError, OSError, subprocess.SubprocessError) as error:
            click_tool = RuntimeError(str(error))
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
                collect(events, out, process, report, skip_reason, click_tool)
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


def collect(events, out, process, report, skip_reason=None, click_tool=None):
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
    menu_bar(events, out, process, report, skip_reason, click_tool)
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
    check_menu_bar(report.get("menuBar"))
    logs = report.get("logs", {})
    require(logs.get("startedExamples") is True and capture_path(logs.get("file"), "callout.log"),
            "the callout log does not show example playback")
    for key, minimum in (("livePosts", 2), ("orderedLivePanels", 2), ("orderedExamples", len(examples))):
        value = logs.get(key)
        require(type(value) is int and value >= minimum, f"the callout log has insufficient {key}")


def check_menu_bar(menu):
    require(isinstance(menu, dict), "the menu bar step is missing")
    if "skipped" in menu:
        reason = menu["skipped"]
        require(menu.keys() == {"skipped"} and isinstance(reason, str) and reason.strip() != "",
                "a skipped menu bar step must give its reason")
        return
    require(menu.get("passed") is True, "the menu bar step did not pass")
    require(rectangle(menu.get("item")), "the menu bar step has an invalid item frame")
    expected, observed = menu.get("expectedLabels"), menu.get("observed")
    require(isinstance(expected, list) and expected and all(isinstance(label, str) for label in expected),
            "the menu bar step has no expected accounts")
    require(isinstance(observed, dict) and rectangle(observed.get("frame"))
            and number(observed.get("primaryScreenHeight")), "the popover has invalid geometry")
    texts = observed.get("texts")
    require(isinstance(texts, list) and all(isinstance(text, str) for text in texts)
            and all(label_shown(label, texts) for label in expected),
            "the popover did not show every fixture account")
    require(menu.get("region") == popover_region(observed) and capture_path(menu.get("screenshot"), "popover.png"),
            "the popover has an invalid capture region or path")
    require(menu.get("closed") is True, "the popover did not close on the second click")
    require(session_restored(menu.get("sessionEnd")), "Enclosure Bar did not restore the menu bar")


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
        run(stage, events, out, report, os.environ.get(SKIP_MENU_BAR, "").strip() or None)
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
