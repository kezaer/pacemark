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
                    if pose != "on-mixed":
                        continue
                    nodes = {node["id"]: node for node in report["geometry"] if node["id"]}
                    for app in ("claudeCode", "codex", "grokBuild", "antigravity"):
                        label = nodes.get(f"agents.app.{app}.name")
                        chip = nodes.get(f"agents.app.{app}")
                        if label is None or chip is None:
                            failures.append(f"{name} is missing the {app} label or action")
                            continue
                        offset = abs(label["y"] + label["h"] / 2 - chip["y"] - chip["h"] / 2)
                        largest_offset = max(largest_offset, offset)
                        if offset > 1:
                            failures.append(f"{name} {app} action is {offset:.2f} pt from the name centre")
    if not failures:
        print(f"Largest Agents chip-to-name centre offset: {largest_offset:.2f} pt")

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
