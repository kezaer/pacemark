"""Check every layout report before marking a live capture pass complete."""
import json
import subprocess
import sys
from pathlib import Path


def tile_surface(capture, card, scale):
    # The access tile stays visible above the setup sheet. Sample its top inset, above the content.
    x = round((card["x"] + card["w"] / 2 - 2) * scale)
    y = round((card["y"] + 7) * scale)
    size = 4 * scale
    pixels = subprocess.check_output([
        "magick", str(capture), "-crop", f"{size}x{size}+{x}+{y}", "+repage",
        "-colorspace", "sRGB", "-depth", "8", "rgb:-",
    ])
    if len(pixels) != size * size * 3:
        raise ValueError("unexpected tile surface raster size")
    return sum(pixels) / len(pixels)


run = Path(sys.argv[1])
reports = {path: json.loads(path.read_text()) for path in sorted(run.glob("*.check.json"))}
failures = []
for path, report in reports.items():
    if report["violations"]:
        failures.append(f"{path.name} has {len(report['violations'])} violations")
    if not path.with_name(path.name.replace(".check.json", ".png")).is_file():
        failures.append(f"{path.name} has no paired capture")
if not reports:
    failures.append("No measured captures")

if "--agents" in sys.argv[2:]:
    poses = ("off", "on-mixed", "on-conflict", "on-checking", "on-remove-failed", "on-antigravity-manual-setup", "on-empty", "on-port-failed", "command-installed",
             "command-homebrew", "command-conflict", "command-not-on-path", "on-mixed-sheet")
    siblings = ("general", "warmUp", "expiringResets", "apiSpend")
    largest_offset = 0
    tile_deltas = []
    for scale in (1, 2):
        for look in ("light", "dark"):
            prefix = f"agents-{scale}x"
            for pane in siblings:
                name = f"agents-reference-{scale}x-{pane}-{look}"
                if run / f"{name}.check.json" not in reports:
                    failures.append(f"{name} is missing")
            for surface in ("standard", "contrast"):
                for pose in poses:
                    name = f"{prefix}-{surface}-{pose}-{look}"
                    report = reports.get(run / f"{name}.check.json")
                    if report is None:
                        failures.append(f"{name} is missing")
                        continue
                    if surface == "contrast":
                        standard_name = f"{prefix}-standard-{pose}-{look}"
                        standard = run / f"{standard_name}.png"
                        contrast = run / f"{name}.png"
                        standard_report = reports.get(run / f"{standard_name}.check.json")
                        if standard_report and standard.is_file() and contrast.is_file():
                            try:
                                card = next(node for node in standard_report["geometry"] if node["id"] == "pds.card")
                                delta = abs(tile_surface(contrast, card, scale) - tile_surface(standard, card, scale))
                                tile_deltas.append(delta)
                                if delta < 1.5:
                                    failures.append(f"{name} tile surface differs by only {delta:.1f}/255 from standard")
                            except StopIteration:
                                failures.append(f"{name} is missing the access tile")
                            except (OSError, subprocess.CalledProcessError, ValueError) as error:
                                failures.append(f"{name} could not measure Increase Contrast: {error}")
                    nodes = {node["id"]: node for node in report["geometry"] if node["id"]}
                    if pose == "on-port-failed":
                        remove = nodes.get("agents.app.claudeCode")
                        connect = nodes.get("agents.app.codex")
                        if not remove or not remove["enabled"] or not connect or connect["enabled"]:
                            failures.append(f"{name} should allow removal and disable connection while the server is unavailable")
                    if pose != "on-mixed":
                        continue
                    address = nodes.get("agents.copyAddress")
                    if address:
                        access_card = next((node for node in report["geometry"]
                                            if node["id"] == "pds.card" and node["y"] <= address["y"]
                                            and address["y"] + address["h"] <= node["y"] + node["h"]), None)
                        if access_card:
                            inset = access_card["y"] + access_card["h"] - address["y"] - address["h"]
                            if abs(inset - 12) > 1 / scale:
                                failures.append(f"{name} address control bottom inset is {inset:.2f} pt, expected 12 pt")
                        else:
                            failures.append(f"{name} address control is outside its card")
                    else:
                        failures.append(f"{name} address control is missing")
                    for app in ("claudeCode", "codex", "grokBuild", "antigravity"):
                        label = nodes.get(f"agents.app.{app}.name")
                        status = nodes.get(f"agents.app.{app}.status")
                        chip = nodes.get(f"agents.app.{app}")
                        if label is None or status is None or chip is None:
                            failures.append(f"{name} is missing the {app} name, status or action")
                            continue
                        row_centre = (label["y"] + status["y"] + status["h"]) / 2
                        offset = abs(row_centre - chip["y"] - chip["h"] / 2)
                        largest_offset = max(largest_offset, offset)
                        if offset > 1:
                            failures.append(f"{name} {app} action is {offset:.2f} pt from the row centre")
    if not failures:
        print(f"Largest Agents chip-to-row centre offset: {largest_offset:.2f} pt")
        print(f"Smallest Increase Contrast tile surface difference: {min(tile_deltas):.1f}/255 across {len(tile_deltas)} pairs")

if "--expiring-resets" in sys.argv[2:]:
    reference = None
    for look in ("light", "dark"):
        for pose in ("few", "many", "stale"):
            name = f"expiring-resets-{pose}-{look}"
            report = reports.get(run / f"{name}.check.json", {})
            edges = []
            for column in ("expires", "remaining"):
                nodes = [node for node in report.get("geometry", [])
                         if node["id"] == f"pds.table.column.{column}"]
                if len(nodes) != 1:
                    failures.append(f"{name} needs one {column} heading track")
                    continue
                node = nodes[0]
                edges.extend((node["x"], node["x"] + node["w"]))
            if len(edges) != 4:
                continue
            if abs(edges[2] - edges[1] - 12) > 0.5:
                failures.append(f"{name} has an incorrect gap between time columns: {edges}")
            if reference is None:
                reference = edges
            elif any(abs(actual - expected) > 0.5 for actual, expected in zip(edges, reference)):
                failures.append(f"{name} time column edges {edges} differ from {reference}")
    if not failures:
        print(f"Expiry column edges {reference} match across few, many and stale in both appearances")

if failures:
    print("\n".join(failures), file=sys.stderr)
    sys.exit(2)
print(f"{len(reports)} measured captures passed")
