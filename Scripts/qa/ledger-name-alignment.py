"""Check the live popover's account axes and grouping rules in the C variants."""

import json
from pathlib import Path
import sys


path = Path(sys.argv[1])
variant = path.name.rsplit("-", 1)[0]
indented = variant != "C2"
vertical = variant in ("C1v-a", "C1v-b")
joined = variant == "C1v-b"
report = json.loads(path.read_text())
nodes = report["geometry"]
measurements = report["ledgerNameAlignment"] = []


def children(node):
    index = nodes.index(node)
    return [child for child in nodes if child["parent"] == index]


def record(label, actual, expected, tolerance=0):
    measurements.append(dict(label=label, value=round(actual, 3), expected=expected, tolerance=tolerance))
    if abs(actual - expected) > tolerance:
        report["violations"].append(f"{label}: {actual:.2f}, expected {expected} ± {tolerance}")


def only(nodes, identifier):
    return next(node for node in nodes if node["id"] == identifier)


def bottom(node):
    return node["y"] + node["h"]


details = {"claude": ("5h", "Weekly", "Fable"), "antigravity": ("5h", "Weekly")}
for provider, names in {"claude": ("Main", "Work"), "codex": ("100", "200"),
                        "grok": ("Main",), "antigravity": ("Main",)}.items():
    card = only(nodes, f"popover.card.{provider}#0")
    content = children(card)
    mark = only(content, "ledger.providerMark")
    rows = [node for node in content if node["title"].endswith(" account")]
    record(f"{provider} account count", len(rows), len(names))
    for row, name in zip(rows, names):
        label = f"{provider} {name}"
        leaves = children(row)
        title = next(node for node in leaves if node["title"].split(",")[0] == name)
        record(f"{label} name-to-mark leading edge (pt)", title["x"] - mark["x"], 0, 0.5)
        expected_limits = details.get(provider, ())
        limits = [node for node in leaves if node["title"] in expected_limits]
        hairlines = [node for node in leaves if node["id"] == "ledger.account.hairline"]
        group_rules = [node for node in leaves if node["id"] == "ledger.account.limitRule"]
        record(f"{label} detail sequence", int(tuple(node["title"] for node in limits) == expected_limits), 1)
        record(f"{label} name-line separator count", len(hairlines), int(bool(expected_limits) and variant != "C1v-a"))
        record(f"{label} vertical separator count", len(group_rules), int(len(expected_limits) > 1 and vertical))
        for limit in limits:
            axis = card["x"] + 30 if indented else title["x"]
            record(f"{label} {limit['title']} leading edge (pt)", limit["x"] - axis, 0, 0.5)
        if hairlines and limits:
            line = hairlines[0]
            record(f"{label} rule inside the name-to-limit gap",
                   int(bottom(title) < line["y"] and bottom(line) < limits[0]["y"]), 1)
            leading = title["x"] if joined else card["x"] + 12
            record(f"{label} rule leading edge (pt)", line["x"] - leading, 0, 0.5)
            record(f"{label} rule trailing inset (pt)", card["x"] + card["w"] - line["x"] - line["w"], 12, 0.5)
            record(f"{label} rule thickness (pt)", line["h"], 0.5, 0.5)
        if group_rules and limits:
            rule = group_rules[0]
            first, last = limits[0], limits[-1]
            record(f"{label} vertical rule-to-name leading edge (pt)", rule["x"] - title["x"], 0, 0.5)
            record(f"{label} vertical rule width (pt)", rule["w"], 0.5, 0.5)
            record(f"{label} vertical rule starts between name and first limit",
                   int(bottom(title) < rule["y"] <= first["y"]), 1)
            record(f"{label} vertical rule ends at last limit center (pt)", bottom(rule) - last["y"] - last["h"] / 2, 0, 0.5)
            record(f"{label} vertical rule clears the limit labels",
                   int(min(n["x"] for n in limits) - rule["x"] - rule["w"] >= 12), 1)
            if joined and hairlines:
                line = hairlines[0]
                record(f"{label} joined rule corner horizontal gap (pt)", rule["x"] - line["x"], 0, 0.5)
                record(f"{label} joined rule corner vertical gap (pt)", rule["y"] - bottom(line), 0, 0.5)
        if provider == "grok":
            record("Grok retained reading, age and badge",
                   int("Stale" in title["title"] and any("56 percent left, 2 h ago" in n["title"] for n in leaves)), 1)
        if provider == "codex":
            count = "4" if name == "100" else "12"
            record(f"{label} banked resets", int(only(leaves, "ledger.bankedResets")["title"] == count), 1)
    if provider == "claude":
        divider = only(content, "pds.divider")
        record("Claude account boundary lies between complete accounts",
               int(bottom(rows[0]) < divider["y"] and bottom(divider) < rows[1]["y"]), 1)

footer = only(nodes, "popover.footer.status")["title"]
record("Footer names Grok as stale", int(footer == "Updated 1 min ago · Grok stale"), 1)
path.write_text(json.dumps(report, indent=2) + "\n")
