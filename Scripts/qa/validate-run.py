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
