"""Check the live popover's account axes and grouping rules in the C variants."""

import json
from pathlib import Path
import struct
import subprocess
import sys


path = Path(sys.argv[1])
variant = path.name.rsplit("-", 1)[0]
indented = variant != "C2"
centered_width = {"C1v-c": 1.5, "C1v-d": 2, "C1v-e": 1.5, "C1v-f": 1.5}.get(variant)
steady = variant in ("C1v-e", "C1v-f")
draws_dividers = variant != "C1v-f"
steady_centers = []
vertical = variant.startswith("C1v-")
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


class PaintedInk:
    def __init__(self, path, window):
        with path.open("rb") as image:
            image.seek(16)
            self.width, height = struct.unpack(">II", image.read(8))
        self.scale = self.width / window["w"]
        self.pixels = subprocess.check_output(["magick", str(path), "-colorspace", "sRGB", "-depth", "8", "rgb:-"])
        if len(self.pixels) != self.width * height * 3:
            raise ValueError(f"Unexpected capture raster size for {path}")

    def delta(self, x, y, substrate):
        offset = (y * self.width + x) * 3
        ref = (y * self.width + substrate) * 3
        return sum(abs(a - b) for a, b in zip(self.pixels[offset:offset+3], self.pixels[ref:ref+3]))

    def first_glyph_center(self, title):
        # The fixture's M and W are connected shapes. Trace the leftmost shape in 2D
        # because the sloping W and the following o can overlap in column projection.
        scale = self.scale
        left = round(title["x"] * scale)
        substrate = left - round(4 * scale)
        ys = range(round(title["y"] * scale), round(bottom(title) * scale))
        xs = range(left - 1, round((title["x"] + title["w"]) * scale))
        ink = {(x, y) for x in xs for y in ys if self.delta(x, y, substrate) >= 85}
        if not ink:
            raise ValueError(f"No painted initial in {title['title']!r}")
        start = min(ink)
        ink.remove(start)
        pending = [start]
        right = start[0]
        while pending:
            x, y = pending.pop()
            right = max(right, x)
            for neighbor in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
                if neighbor in ink:
                    ink.remove(neighbor)
                    pending.append(neighbor)
        return (start[0] + right + 1) / (2 * scale)

    def rule_center(self, rule):
        scale = self.scale
        y = round((rule["y"] + rule["h"] / 2) * scale)
        left = round((rule["x"] - 2) * scale)
        right = round((rule["x"] + rule["w"] + 2) * scale)
        # Read the straight midsection. Contrast-weighted edge pixels account for
        # the antialiasing of a rule placed at a fractional point coordinate.
        weights = [max(0, self.delta(x, y, left - 2) - 3) for x in range(left, right)]
        if not sum(weights):
            raise ValueError("No painted grouping rule")
        return sum((x + .5) * weight for x, weight in zip(range(left, right), weights)) / (sum(weights) * scale)


paint = PaintedInk(path.with_name(path.name.replace(".check.json", ".png")), nodes[0]) if centered_width else None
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
        record(f"{label} name-line separator count", len(hairlines), int(bool(expected_limits) and (joined or not vertical)))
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
            if steady:
                center = paint.rule_center(rule)
                steady_centers.append((label, center - card["x"]))
                if name == "Main":
                    glyph_center = paint.first_glyph_center(title)
                    record(f"{label} painted rule-to-M center (pt)", center - glyph_center, 0, 0.5)
            elif paint:
                glyph_center = paint.first_glyph_center(title)
                record(f"{label} painted first glyph center (pt)", glyph_center, rule["x"] + rule["w"] / 2, 0.5)
                record(f"{label} painted rule-to-first-glyph center (pt)", paint.rule_center(rule) - glyph_center, 0, 0.5)
            else:
                record(f"{label} vertical rule-to-name leading edge (pt)", rule["x"] - title["x"], 0, 0.5)
            record(f"{label} vertical rule width (pt)", rule["w"], centered_width or 0.5, 0.5)
            if steady:
                record(f"{label} vertical rule starts below the name", int(bottom(title) < rule["y"]), 1)
            else:
                record(f"{label} vertical rule starts between name and first limit",
                       int(bottom(title) < rule["y"] <= first["y"]), 1)
            if steady:
                top_overhang = first["y"] + first["h"] / 2 - rule["y"]
                bottom_overhang = bottom(rule) - last["y"] - last["h"] / 2
                record(f"{label} rule overhang above first label center (pt)", top_overhang, 6.5, 0.5)
                record(f"{label} rule overhang below last label center (pt)", bottom_overhang, 6.5, 0.5)
                record(f"{label} rule overhang symmetry (pt)", top_overhang - bottom_overhang, 0, 0.5)
            else:
                record(f"{label} vertical rule ends at last limit center (pt)", bottom(rule) - last["y"] - last["h"] / 2, 0, 0.5)
            clearance = min(n["x"] for n in limits) - rule["x"] - rule["w"]
            minimum = 8 if centered_width else 12
            record(f"{label} rule-to-label gap meets {minimum} pt", int(clearance >= minimum), 1)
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
    if provider == "claude" and not draws_dividers:
        record("Claude account divider count", sum(node["id"] == "pds.divider" for node in content), 0)
    if provider == "claude" and draws_dividers:
        divider = only(content, "pds.divider")
        record("Claude account boundary lies between complete accounts",
               int(bottom(rows[0]) < divider["y"] and bottom(divider) < rows[1]["y"]), 1)

if steady_centers:
    reference = steady_centers[0][1]
    for label, center in steady_centers[1:]:
        record(f"{label} painted rule x matches {steady_centers[0][0]} (pt)", center - reference, 0, 0.5)

footer = only(nodes, "popover.footer.status")["title"]
record("Footer names Grok as stale", int(footer == "Updated 1 min ago · Grok stale"), 1)
path.write_text(json.dumps(report, indent=2) + "\n")
