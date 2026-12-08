"""Check every layout report before marking a live capture pass complete."""
import json
import sys
from pathlib import Path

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
    poses = ("off", "on-mixed", "on-conflict", "on-empty", "on-port-failed", "command-installed",
             "command-homebrew", "command-conflict", "command-not-on-path", "on-mixed-sheet")
    siblings = ("general", "warmUp", "expiringResets", "apiSpend")
    largest_offset = 0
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
                        standard = run / f"{prefix}-standard-{pose}-{look}.png"
                        contrast = run / f"{name}.png"
                        if standard.is_file() and contrast.is_file() and standard.read_bytes() == contrast.read_bytes():
                            failures.append(f"{name} is identical to its standard capture")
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
