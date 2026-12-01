"""Drive the app's file handshake, capture the main menu bar, and grade the evidence."""

import json
import math
import os
from pathlib import Path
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


def pixel_evidence(baseline, capture, region, ready, presentation):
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

    def baseline(name):
        try:
            ready = read_event(events / f"{name}.ready.json", process, 25)
            region = strip(ready)
            path = out / f"{name}-baseline.png"
            screenshot(region, path)
            if path.stat().st_size == 0:
                raise RuntimeError("Empty baseline capture.")
            report["baselines"][name] = {
                "screenshot": f"{out.name}/{path.name}", "region": region, "observed": ready,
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
            record["changedPixelFraction"] = pixel_evidence(before, path, region, ready, observed)
            record["passed"] = True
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
    report["appFinished"] = read_event(events / "finished.json", process, 5) is True


def passed(report):
    expected = report.get("expectedExamples", [])
    presentations = report.get("presentations", {})
    logs = report.get("logs", {})
    planned = {"live-alert": "live-alert", "settings-alert": "settings-alert"}
    planned.update({f"example-{index}": name for index, name in enumerate(expected)})
    return (
        report.get("appFinished") is True
        and not report.get("errors")
        and report.get("resetChips") == {"owned": True, "shadow": True, "folder": True}
        and sorted(report.get("t3Logins", [])) == ["Fixture Shadow", "Fixture Shadow Off"]
        and len(expected) > 1 and len(set(expected)) == len(expected)
        and all(isinstance(name, str) and name.startswith("example.") for name in expected)
        and presentations.keys() == planned.keys()
        and all(
            record.get("passed") is True
            and record.get("identifier") == planned[key]
            and record.get("observed", {}).get("identifier") == planned[key]
            and record["observed"].get("settingsFrontmost") is (key == "settings-alert")
            and record.get("changedPixelFraction", 0) >= 0.12
            and bool(record.get("screenshot"))
            and bool(record.get("baseline"))
            for key, record in presentations.items()
        )
        and logs.get("livePosts", 0) >= 2
        and logs.get("orderedLivePanels", 0) >= 2
        and logs.get("orderedExamples", 0) >= len(expected)
        and logs.get("startedExamples") is True
    )


def verify(path, sha):
    try:
        report = json.loads(Path(path).read_text())
        return (report.get("version") == 1 and report.get("sha") == sha
                and report.get("passed") is True and passed(report))
    except (OSError, ValueError, TypeError, AttributeError, KeyError):
        return False


def interrupted(_signal, _frame):
    raise KeyboardInterrupt


if __name__ == "__main__":
    if sys.argv[1] == "--verify":
        sys.exit(0 if verify(*sys.argv[2:]) else 1)
    stage, events, out = map(Path, sys.argv[1:4])
    sha = sys.argv[4]
    signal.signal(signal.SIGTERM, interrupted)
    report = {
        "version": 1, "sha": sha, "presentations": {}, "baselines": {}, "errors": [],
        "macOS": subprocess.check_output(["/usr/bin/sw_vers", "-productVersion"], text=True).strip(),
    }
    destination = out.parent / "report.json"
    try:
        run(stage, events, out, report)
    except (RuntimeError, OSError, subprocess.SubprocessError, KeyboardInterrupt) as error:
        report["errors"].append(str(error) or type(error).__name__)
    report["passed"] = passed(report)
    temp = out / "report.json"
    temp.write_text(json.dumps(report, indent=2) + "\n")
    os.replace(temp, destination)
    print(f"Live smoke {'passed' if report['passed'] else 'failed'}: {destination}")
    sys.exit(0 if report["passed"] else 1)
