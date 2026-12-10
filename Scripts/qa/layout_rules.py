"""Measure layout from capture-relative Accessibility frames and the paired PNG."""

import json
import re
import struct
import subprocess
import sys
from collections import defaultdict
from pathlib import Path


def table_column(node, centers):
    if node["id"] in ("minus.circle", "ellipsis"):
        return len(centers)
    midpoint = node["x"] + node["w"] / 2
    return min(range(len(centers)), key=lambda index: abs(centers[index] - midpoint))


def capture_words(path):
    helper = Path(__file__).resolve().parents[2] / "Tools/PacemarkQA/.build/debug/PacemarkQA"
    try:
        payload = subprocess.check_output([helper, "words", str(path)], text=True, timeout=5)
    except subprocess.TimeoutExpired:
        payload = subprocess.check_output([helper, "words-fast", str(path)], text=True, timeout=30)
    return json.loads(payload)

def card_header_spacing(card, children):
    first_item = next((n for n in children if n["id"] == "pds.item"), None)
    if first_item is None:
        return None
    header = [
        n for n in children if n["y"] < first_item["y"]
        and n["role"] in ("AXHeading", "AXStaticText", "AXButton", "AXCheckBox", "AXMenuButton")
    ]
    if not header:
        return None
    band = next((n for n in children if n["id"] == "pds.card.headerBand"), None)
    above = min(n["y"] for n in header) - (band["y"] if band else card["y"])
    below = (band["y"] + band["h"] if band else first_item["y"]) - max(n["y"] + n["h"] for n in header)
    return header, above, below


LEDGER_RHYTHM_POSES = {
    "ledger-card-insets": {
        "claude": [3],
        "codex": [0, 0],
        "grok": [0],
        "antigravity": [0],
    },
    "x-subscription-separate": {"grok": [0, 0]},
}


def ledger_rhythm_measurements(nodes, fixture, scale):
    """Measure the provider card edges and the space between complete account groups."""
    children = defaultdict(list)
    for index, node in enumerate(nodes):
        children[node["parent"]].append(index)

    def descendants(index):
        for child in children[index]:
            yield nodes[child]
            yield from descendants(child)

    def matching(elements, identifier):
        return [node for node in elements if node["id"] == identifier]

    def one(elements, identifier):
        matches = matching(elements, identifier)
        if len(matches) != 1:
            raise ValueError(f"{fixture}: expected one {identifier}, found {len(matches)}")
        return matches[0]

    def bottom(node):
        return node["y"] + node["h"]

    def measure(label, value, expected):
        return {"rule": label, "points": [round(value, 3)], "pass": abs(value - expected) <= 1 / scale}

    measurements = []
    for provider, counts in LEDGER_RHYTHM_POSES[fixture].items():
        card = one(nodes, f"popover.card.{provider}#0")
        siblings = children[nodes.index(card)]
        rows = [i for i in siblings if nodes[i]["role"] == "AXGroup" and nodes[i]["title"].endswith(" account")]
        if len(rows) != len(counts):
            raise ValueError(f"{fixture}: expected {len(counts)} {provider} accounts, found {len(rows)}")
        items = [nodes[i] for i in siblings if nodes[i]["id"] == "pds.item"]
        if len(items) != len(rows):
            raise ValueError(f"{fixture}: missing {provider} account layout frames")
        leaves = list(descendants(nodes.index(card)))
        header = one(leaves, "pds.card.title")
        mark = one(leaves, "ledger.providerMark")
        inset_top = min(header["capTopY"], mark["y"]) - card["y"]
        measurements.append(measure(f"{provider} top inset (12 pt)", inset_top, 12))
        previous_name = None
        for index, (row, detail_count) in enumerate(zip(rows, counts)):
            row_nodes = list(descendants(row))
            name = one(row_nodes, "ledger.account.name")
            details = matching(row_nodes, "ledger.account.detailLabel")
            if len(details) != detail_count:
                raise ValueError(f"{fixture}: expected {provider} row {index + 1} to have {detail_count} detail rows")
            if details:
                limits = one(row_nodes, "ledger.account.limitRule")
                for upper, lower in zip(details, details[1:]):
                    measurements.append(measure(f"{provider} detail pitch (22 pt)",
                                                lower["baselineY"] - upper["baselineY"], 22))
            else:
                one(row_nodes, "ledger.account.inlineReading")
            if index:
                measurements.append(measure(f"{provider} account group gap (8 pt)",
                                            items[index]["y"] - bottom(items[index - 1]), 8))
                if detail_count == 0 and counts[index - 1] == 0:
                    measurements.append(measure(f"{provider} inline account pitch (28 pt)",
                                                name["baselineY"] - previous_name["baselineY"], 28))
            previous_name = name
        if details:
            tail = max(details[-1]["baselineY"], bottom(limits))
        else:
            chips = [n for n in row_nodes if n["id"] in {"ledger.account.badge", "ledger.account.plan", "ledger.bankedResets"}]
            tail = max(name["baselineY"], max(map(bottom, chips), default=name["baselineY"]))
        inset_bottom = bottom(card) - tail
        measurements.append(measure(f"{provider} bottom inset (12 pt)", inset_bottom, 12))
        # AX snaps the two edges independently. Each must still be within one pixel of 12 pt.
        symmetry = {"rule": f"{provider} top and bottom inset difference",
                    "points": [round(inset_top - inset_bottom, 3)],
                    "pass": abs(inset_top - inset_bottom) <= 2 / scale}
        measurements.append(symmetry)
    return measurements


def check(path, report):
    nodes = report["geometry"]
    for node in nodes:
        if node["role"] == "AXTextField" and not node["title"]:
            node["title"] = node.get("placeholder", "")
        if node["role"] == "AXDateTimeArea" and not node["title"]:
            node["title"] = "Time of day"
    width, height = nodes[0]["w"], nodes[0]["h"]
    max_single_line_label_height = 17
    sheets = {i for i, node in enumerate(nodes) if node["role"] == "AXSheet"}
    measurements = report["measurements"] = []
    violations = report["violations"]

    def record(rule, label, value, passes):
        measurements.append({"rule": rule, "label": label, "value": round(value, 3)})
        if not passes:
            violations.append(f"{rule} {label}: {value:.2f}")

    def right(n):
        return n["x"] + n["w"]

    def bottom(n):
        return n["y"] + n["h"]

    def visible(n, *, include_feather=True):
        if n["y"] < 0 or bottom(n) > height or n["x"] < 0 or right(n) > width:
            return False
        parent = n["parent"]
        # Native sheets dim the window behind them without removing its AX nodes.
        in_sheet = not sheets or n["role"] == "AXSheet"
        while parent >= 0:
            in_sheet = in_sheet or parent in sheets
            ancestor = nodes[parent]
            if ancestor["role"] == "AXScrollArea":
                lower_edge = bottom(ancestor) if include_feather else ink_bottom.get(parent, bottom(ancestor))
                if n["y"] < ancestor["y"] or bottom(n) > lower_edge:
                    return False
            parent = ancestor["parent"]
        return in_sheet

    groups = defaultdict(list)
    for i, n in enumerate(nodes):
        groups[n["parent"]].append(i)
    # Match PopoverScrollMetrics and PopoverScrollFeather. The bottom 14pt
    # intentionally fade when more than 4pt of content extends below the viewport.
    # Measure text ink where the scroll mask leaves it opaque.
    ink_bottom = {
        i: bottom(n) - 14
        for i, n in enumerate(nodes)
        if n["role"] == "AXScrollArea" and n["id"] == "popover.cards"
        and any(bottom(nodes[j]) > bottom(n) + 4 for j in groups[i])
    }
    rows = [n for n in nodes if n["role"] == "AXRow"]
    brand = next((n for n in nodes if n["title"].startswith("Pacemark, v")), None)
    if rows and brand:
        gap = rows[0]["y"] - bottom(brand)
        record("B12", "Sidebar header to list (pt)", gap, abs(gap - 12) <= 1)

    for i, card in enumerate(nodes):
        if card["id"] != "pds.card" and not card["id"].startswith("popover.card."):
            continue
        children = [nodes[j] for j in groups[i]]
        header_spacing = card_header_spacing(card, children)
        if header_spacing and all(visible(n) for n in header_spacing[0]) and card["y"] >= 0:
            header, above, below = header_spacing
            record(
                "B9",
                header[0]["title"] + " header padding difference (pt)",
                abs(above - below),
                abs(above - below) <= 1,
            )
            record(
                "B9",
                header[0]["title"] + " minimum header padding (pt)",
                min(above, below),
                min(above, below) >= 8,
            )
        edges = []
        for j in groups[i]:
            row = nodes[j]
            form = row["id"] == "pds.row" or any(
                n["id"] == "pds.form.bounds" and n["y"] <= row["y"] and bottom(row) <= bottom(n)
                for n in children
            )
            if form and row["role"] == "AXGroup" and visible(row):
                leaves = [nodes[k] for k in groups[j]]
                controls = [
                    n for n in leaves if n["role"]
                    in ("AXButton", "AXCheckBox", "AXRadioGroup", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXColorWell")
                ]
                if controls:
                    trailing = max(controls, key=right)
                    # A slider's printed value is part of the control's visual edge.
                    # VoiceOver already gets that value from the slider.
                    guide = next((n for n in leaves if n["id"] == "pds.form.control"), trailing)
                    edges.append((trailing["title"], right(guide)))
        for n in children:
            if visible(n) and n["id"] == "minus.circle" and n["title"].startswith("Remove"):
                edges.append((n["title"], right(n)))
        if len(edges) > 1:
            for title, x in edges:
                delta = max(edge for _, edge in edges) - x
                record("B7", title + " trailing alignment (pt)", delta, delta <= 1)

        for picker in (n for n in nodes if n["role"] == "AXPopUpButton" and n["title"] in ("First tile", "Second tile")):
            if visible(picker) and card["y"] <= picker["y"] < bottom(card):
                expected = (card["w"] - 2 * 12 - 8) / 2
                record("B7", picker["title"] + " column width difference (pt)", abs(picker["w"] - expected),
                       abs(picker["w"] - expected) <= 1)

        heights = defaultdict(list)
        for marker in (n for n in children if n["id"] == "pds.form.bounds" and visible(n)):
            rows_here = [
                j
                for j in groups[i]
                if nodes[j]["role"] == "AXGroup"
                and nodes[j]["y"] >= marker["y"]
                and bottom(nodes[j]) <= bottom(marker)
            ]
            for row_index in rows_here:
                leaves = [nodes[k] for k in groups[row_index]]
                labels = [n for n in leaves if n["role"] == "AXStaticText"]
                if labels:
                    first_label = labels[0]
                    help_labels = [label for label in labels[1:] if label["y"] >= bottom(first_label)]
                    kind = (
                        "stacked controls"
                        if any(n["role"] == "AXDateTimeArea" for n in leaves)
                        else ("form with help" if help_labels else "form single line")
                    )
                    # Wrapped help legitimately increases the row's height.
                    wrapped_help = tuple(label["h"] for label in help_labels if label["h"] > max_single_line_label_height)
                    heights[kind, wrapped_help].append((first_label["title"], marker["h"]))
        for item in (n for n in children if n["id"] == "pds.item"):
            if not visible(item):
                continue
            members = [
                n
                for n in children
                if n["role"] in ("AXStaticText", "AXLink", "AXButton", "AXGroup")
                and n["y"] >= item["y"]
                and bottom(n) <= bottom(item)
            ]
            if len(members) == 1:
                n = members[0]
                if n["role"] == "AXStaticText" and n["h"] <= max_single_line_label_height or n["role"] == "AXLink":
                    heights["one line"].append((n["title"], item["h"]))
        for entries in heights.values():
            for title, h in entries:
                delta = max(v for _, v in entries) - h
                record("B10", title + " same-kind row height difference (pt)", delta, delta <= 1)

        # The visible column headings define the table. Group related content
        # (such as the account name and plan) before comparing adjacent columns.
        first = next((n for n in children if n["role"] == "AXStaticText" and n["title"] == "Account"), None)
        if first:
            headings = sorted(
                (n for n in children if n["role"] == "AXStaticText" and abs(n["y"] - first["y"]) <= 1),
                key=lambda n: n["x"],
            )
            centers = [n["x"] + n["w"] / 2 for n in headings]

            cells = [
                n
                for n in children
                if visible(n)
                and n["y"] >= bottom(first)
                and n["role"] in ("AXTextField", "AXStaticText", "AXMenuButton", "AXCheckBox", "AXButton")
            ]
            for left in cells:
                neighbor = min(
                    (
                        n
                        for n in cells
                        if n["x"] > left["x"]
                        and table_column(n, centers) > table_column(left, centers)
                        and left["y"] < bottom(n)
                        and bottom(left) > n["y"]
                    ),
                    key=lambda n: n["x"],
                    default=None,
                )
                if neighbor:
                    gap = neighbor["x"] - right(left)
                    record("B11", left["title"] + " to " + neighbor["title"] + " (pt)", gap, gap >= 8)
        fields = [n for n in children if n["role"] == "AXTextField" and visible(n)]
        for menu in (n for n in children if n["role"] == "AXMenuButton" and visible(n)):
            neighbors = [
                n for n in fields if n["x"] >= right(menu) and n["y"] < bottom(menu) and bottom(n) > menu["y"]
            ]
            if neighbors:
                gap = min(n["x"] for n in neighbors) - right(menu)
                record("B11", menu["title"] + " to next field (pt)", gap, gap >= 8)

    # Sample the local control interior, avoiding rounded borders and adjacent chrome.
    # The median represents the substrate; use the stronger light/dark glyph extreme.
    pixels = subprocess.check_output(["magick", str(path), "-colorspace", "sRGB", "-depth", "8", "rgb:-"])
    with open(path, "rb") as png:
        png.seek(16)
        pw, ph = struct.unpack(">II", png.read(8))
    scale = pw / width
    if abs(ph - height * scale) > 1 or len(pixels) != pw * ph * 3:
        raise ValueError("Capture dimensions do not match the measured accessibility window")
    linear = [
        v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in (i / 255 for i in range(256))
    ]
    # Read actual painted words in addition to AX frames. This separates chips,
    # values and text inside compound controls which share one accessibility node.
    words = capture_words(path)
    def color(x, y):
        i = (round(y * scale) * pw + round(x * scale)) * 3
        return pixels[i:i + 3]

    def luminance(rgb):
        return sum(weight * linear[channel] for weight, channel in zip((0.2126, 0.7152, 0.0722), rgb))

    def words_in(node):
        return [word for word in words
                if node["x"] <= (word["x"] + word["w"] / 2) * width <= right(node)
                and node["y"] <= (word["y"] + word["h"] / 2) * height <= bottom(node)]

    def ink_delta(x, y, reference_x):
        here, there = (y * pw + x) * 3, (y * pw + reference_x) * 3
        return sum(abs(a - b) for a, b in zip(pixels[here:here + 3], pixels[there:there + 3]))

    def painted_initial_center(title):
        # Trace the leftmost connected shape in 2D: a sloping capital and the next
        # letter can overlap in a column projection.
        left = round(title["x"] * scale)
        substrate = left - round(4 * scale)
        ink = {(x, y) for x in range(left - 1, round(right(title) * scale))
               for y in range(round(title["y"] * scale), round(bottom(title) * scale))
               if ink_delta(x, y, substrate) >= 85}
        if not ink:
            return None
        start = min(ink)
        ink.remove(start)
        pending, last = [start], start[0]
        while pending:
            x, y = pending.pop()
            last = max(last, x)
            for neighbor in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
                if neighbor in ink:
                    ink.remove(neighbor)
                    pending.append(neighbor)
        return (start[0] + last + 1) / (2 * scale)

    def painted_rule_center(rule):
        y = round((rule["y"] + rule["h"] / 2) * scale)
        left, right_edge = round((rule["x"] - 2) * scale), round((right(rule) + 2) * scale)
        # Contrast-weight the straight midsection to read an antialiased fractional stroke.
        weights = [max(0, ink_delta(x, y, left - 2) - 3) for x in range(left, right_edge)]
        if not sum(weights):
            return None
        return sum((x + .5) * w for x, w in zip(range(left, right_edge), weights)) / (sum(weights) * scale)

    # Ledger accounts: names align to provider marks and a rule groups multi-quota accounts.
    rule_offsets = []
    quota_fixture = {}
    for i, card in enumerate(nodes):
        # A card can run past the viewport (the bottom card of a scrolled list). Its
        # visible account rows are still measured.
        if not card["id"].startswith("popover.card."):
            continue
        children = [nodes[j] for j in groups[i]]
        mark = next((n for n in children if n["id"] == "ledger.providerMark"), None)
        if not mark:
            continue
        label = card["id"].removeprefix("popover.card.")
        dividers = sum(n["id"] == "pds.divider" for n in children)
        record("L4", f"{label} dividers between accounts", dividers, dividers == 0)
        for j in groups[i]:
            row = nodes[j]
            if row["role"] != "AXGroup" or not row["title"].endswith(" account") or not visible(row):
                continue
            leaves = [nodes[k] for k in groups[j]]
            texts = [n for n in leaves if n["role"] == "AXStaticText"]
            if not texts:
                continue
            name = texts[0]
            account = f"{label} {row['title']}"
            delta = name.get("inkX", name["x"]) - mark["x"]
            record("L1", f"{account} name to header mark leading edge (pt)", delta, abs(delta) <= 0.5)
            limits = [n for n in leaves if n["id"] == "ledger.account.detailLabel"]
            inline = [n for n in leaves if n["id"] == "ledger.account.inlineReading"]
            help_line = next((n for n in leaves if n["id"] == "ledger.account.helpLine"), None)
            rules = [n for n in leaves if n["id"] == "ledger.account.limitRule"]
            quota_fixture[account] = (row, name, limits, inline, help_line)
            record("L2", f"{account} detail rows are grouped", len(limits), len(limits) != 1 and not (limits and inline))
            record("L2", f"{account} limit rules for {len(limits)} limits", len(rules), len(rules) == int(len(limits) > 1))
            if limits:
                edge = limits[0]["x"]
                spread = max(abs(n["x"] - edge) for n in limits)
                record("L2", f"{account} limit label leading edges spread (pt)", spread, spread <= 0.5)
            if not rules or len(limits) < 2:
                continue
            rule, first, last = rules[0], limits[0], limits[-1]
            top = first["y"] + first["h"] / 2 - rule["y"]
            below = bottom(rule) - last["y"] - last["h"] / 2
            covered = sum(rule["y"] <= n["y"] + n["h"] / 2 <= bottom(rule) for n in limits)
            record("L2", f"{account} limit label centers covered by rule", covered, covered == len(limits))
            record("L2", f"{account} rule width (pt)", rule["w"], abs(rule["w"] - 1.5) <= 0.25)
            record("L2", f"{account} rule overhang above first limit (pt)", top, abs(top - 6.5) <= 0.5)
            record("L2", f"{account} rule overhang below last limit (pt)", below, abs(below - 6.5) <= 0.5)
            record("L2", f"{account} rule starts below the name", rule["y"] - bottom(name), rule["y"] > bottom(name))
            gap = min(n["x"] for n in limits) - right(rule)
            record("L2", f"{account} rule to limit labels (pt)", gap, gap >= 8)
            rule_offsets.append((account, rule["x"] + rule["w"] / 2 - mark["x"]))
            if name["title"].startswith("M") and visible(row, include_feather=False):
                glyph, stroke = painted_initial_center(name), painted_rule_center(rule)
                if glyph is None or stroke is None:
                    violations.append(f"L3 {account}: painted M or rule not found")
                else:
                    record("L3", f"{account} painted rule to M centre (pt)", stroke - glyph, abs(stroke - glyph) <= 0.5)
    pose = Path(path).stem
    if pose.startswith("ledger-single-detail-"):
        for account, detail_count, content_height in [
            ("antigravity#0 Main account", 0, 42),
            ("claude#0 Work account", 2, 64),
            ("claude#0 Main account", 3, 86),
            ("claude#0 Studio account", 0, 42),
        ]:
            record("L2", f"{account} quota fixture row present", int(account in quota_fixture), account in quota_fixture)
            if account not in quota_fixture:
                continue
            row, name, limits, inline, help_line = quota_fixture[account]
            record("L2", f"{account} fixture detail count", len(limits), len(limits) == detail_count)
            record("L2", f"{account} fixture inline count", len(inline), len(inline) == int(detail_count == 0))
            record("L2", f"{account} fixture row height (pt)", row["h"], abs(row["h"] - content_height) <= 0.5)
            if detail_count == 0:
                record("L2", f"{account} keeps its recovery message", int(help_line is not None),
                       help_line is not None and help_line["title"] == "Signed out · showing last reading")
                if inline:
                    resets = "resets in" in inline[0]["title"].lower()
                    record("L2", f"{account} inline reading reports its cached reset", int(resets), resets)
                    delta = inline[0]["y"] + inline[0]["h"] / 2 - name["y"] - name["h"] / 2
                    record("L2", f"{account} inline reading to name center (pt)", delta, abs(delta) <= 0.5)
                    record("L2", f"{account} inline reading height (pt)", inline[0]["h"], inline[0]["h"] <= 20)
                if help_line:
                    gap = help_line["y"] - bottom(name)
                    record("L2", f"{account} help line sits below the name", gap, gap >= 0)
                    delta = help_line.get("inkX", help_line["x"]) - name.get("inkX", name["x"])
                    record("L2", f"{account} help line to name leading edge (pt)", delta, abs(delta) <= 0.5)
                    if inline:
                        gap = help_line["y"] - bottom(inline[0])
                        record("L2", f"{account} inline reading to help line gap (pt)", gap, gap >= 0)
    if pose.startswith("ledger-groups-"):
        cards = sorted(
            (n for n in nodes if n["id"].startswith("popover.card.") and n["id"] != "popover.card.spend#0"),
            key=lambda n: (n["x"], n["y"]),
        )
        for upper, lower in zip(cards, cards[1:]):
            if upper["x"] == lower["x"]:
                gap = lower["y"] - bottom(upper)
                record("Ledger", f"{upper['id']} to {lower['id']} gap (pt)", gap, abs(gap - 6) <= 0.5)
        footer = next((n["title"] for n in nodes if n["id"] == "popover.footer.status"), "")
        record("L5", f"footer names the stale accounts: {footer!r}", 0,
               footer.replace("1 minute ago", "1m ago") in ("Updated 1m ago · X Subscription, Copilot stale", "Updated 1m ago · 2 stale"))
        grok = next((j for j, n in enumerate(nodes) if n["id"] == "popover.card.grok#0"), None)
        leaves = [n for j in groups.get(grok, []) for n in [nodes[j]] + [nodes[k] for k in groups[j]]]
        kept = any("Stale" in n["title"] for n in leaves) and any("resets in" in n["title"].lower() for n in leaves)
        aged = any(n["title"].endswith(" ago") for n in leaves)
        record("L5", "stale X Subscription keeps its badge, reading and cached reset", 0, kept and not aged)
        multi = sum(n["id"] == "ledger.account.limitRule" for n in nodes)
        record("L5", "limit rules (Claude Main, Claude Work, Antigravity Main)", multi, multi == 3)
        headings = {n["title"] for n in nodes if n["role"] == "AXStaticText" and n["title"] in ("Read", "Resets")
                    and any(c["id"] == "popover.card.copilot#0" and c["y"] <= n["y"] < bottom(c) for c in nodes)}
        record("L5", f"Copilot without a reading omits column headings: {sorted(headings)}", len(headings), not headings)
        copilot = next((j for j, n in enumerate(nodes) if n["id"] == "popover.card.copilot#0"), None)
        rows = [nodes[j] for j in groups.get(copilot, [])
                if nodes[j]["role"] == "AXGroup" and nodes[j]["title"].endswith(" account")]
        record("L5", "Copilot row present", len(rows), len(rows) == 1)
    if rule_offsets:
        reference = rule_offsets[0][1]
        for account, offset in rule_offsets:
            record("L3", f"{account} rule x from its mark vs {rule_offsets[0][0]} (pt)", offset - reference,
                   abs(offset - reference) <= 0.5)

    if pose.startswith("capability-failure-"):
        claude = next((n for n in nodes if n["id"] == "popover.card.claude#0"), None)
        spend = next((n for n in nodes if n["id"] == "popover.card.spend#0"), None)
        gap = spend["y"] - bottom(claude) if claude and spend else 0
        record("Ledger", "Capability card to API Spend gap (pt)", gap, abs(gap - 8) <= 1)
    if pose.startswith("sign-in-"):
        labels = [n["title"] for n in nodes if n["title"] in ("Pace", "Left", "Used", "Read", "Resets")]
        record("Ledger", "Sign-in card omits reading headings", len(labels), not labels)
    if pose in ("empty-light", "empty-dark"):
        titles = {n["title"] for n in nodes}
        has_empty_state = {"No accounts to show", "Set Up Accounts…"} <= titles
        record("Ledger", "Empty state has a setup action", int(has_empty_state), has_empty_state)
    if pose.startswith("menuBar-top-"):
        general = {n["role"]: n for n in nodes if n["id"] == "pane.general"}
        glyph, label = general.get("AXImage"), general.get("AXStaticText")
        if not (brand and glyph and label):
            violations.append("Sidebar alignment: missing identity or General row")
        else:
            def ink_columns(left, top, right_edge, bottom_edge, is_ink):
                columns = []
                for y in range(round(top * scale), round(bottom_edge * scale)):
                    row = y * pw * 3
                    for x in range(round(left * scale), round(right_edge * scale)):
                        offset = row + x * 3
                        if is_ink(pixels[offset:offset + 3], y / scale):
                            columns.append(x)
                return columns

            # The header is text only: its painted leading edge must match the painted
            # leading edge of the navigation glyphs (General is unselected in this fixture).
            background_x = max(right(brand), right(label)) + 8

            def is_text(rgb, y):
                return abs(sum(rgb) - sum(color(background_x, y))) >= 3 * 25

            middle = brand["y"] + brand["h"] / 2
            glyph_ink = ink_columns(glyph["x"] - 2, glyph["y"], right(glyph), bottom(glyph), is_text)
            for name, top, lower in (("Title", brand["y"], middle), ("Version", middle, bottom(brand))):
                header_text = ink_columns(brand["x"] - 2, top, right(brand), lower, is_text)
                if not (header_text and glyph_ink):
                    violations.append(f"Sidebar alignment: {name} or General glyph missing")
                    continue
                delta = (min(header_text) - min(glyph_ink)) / scale
                record("B13", f"{name} to navigation glyph leading edge (pt)", delta, abs(delta) <= 1)

    if pose.startswith(("warmUp-enabled-", "warmUp-twelve-hour-")):
        scheduled = not pose.startswith("warmUp-enabled-any-time-")
        pickers = [n for n in nodes if n["role"] == "AXDateTimeArea" and visible(n)]
        record("B6", "Visible Warm-Up time pickers", len(pickers), len(pickers) == (2 if scheduled else 0))
        active = next((n for n in nodes if n["role"] == "AXRadioGroup" and n["title"] == "Active hours"), None)
        if scheduled and active and len(pickers) == 2:
            separate = all(n["parent"] != active["parent"] and n["y"] > bottom(active) for n in pickers)
            record("B10", "Warm-Up times use a separate row", int(separate), separate)
            end = next((n for n in pickers if n["title"] == "to"), None)
            stepper = next((n for n in nodes if n["role"] == "AXIncrementor" and nodes[n["parent"]] is end), None)
            if stepper:
                # A native stepper's AX frame includes blank space to the right of its bezel.
                y = round((stepper["y"] + stepper["h"] / 2) * scale)
                outside = round(right(stepper) * scale)
                start = round((stepper["x"] + stepper["w"] / 2) * scale)
                edge = next((x + 1 for x in range(outside - 1, start - 1, -1) if ink_delta(x, y, outside) >= 12), None)
                if edge is not None:
                    delta = abs(edge / scale - right(active))
                    record("B7", "Warm-Up stepper painted trailing alignment (pt)", delta, delta <= 1)
                else:
                    violations.append("B7 Warm-Up stepper bezel missing")
            else:
                violations.append("B7 Warm-Up end time stepper missing")

    for n in nodes:
        if not visible(n):
            continue
        if n["id"].startswith("warmUp.") and n["role"] == "AXCheckBox" and n["enabled"]:
            cx, cy = n["x"] + n["w"] / 2, n["y"] + n["h"] / 2
            bg = luminance(color(n["x"] - 2, cy)) + 0.05
            sides = []
            for x, y, dx, dy in [(n["x"], cy, 1, 0), (right(n), cy, -1, 0),
                                 (cx, n["y"], 0, 1), (cx, bottom(n), 0, -1)]:
                edge = [luminance(color(x + dx * i / scale, y + dy * i / scale)) + 0.05
                        for i in range(-1, round(3 * scale))]
                sides.append(max(max(v / bg, bg / v) for v in edge))
            ratio = min(sides)
            record("B8", n["id"] + " checkbox outline", ratio, ratio >= 3)
        if n["role"] == "AXDateTimeArea" and n["title"] in ("From", "to"):
            value = "".join(w["text"] for w in words_in(n)).replace(" ", "")
            complete = bool(re.fullmatch(r"[0-9]{1,2}:[0-9]{2}(?:[AaPp][Mm])?", value))
            if pose.startswith("warmUp-twelve-hour"):
                expected = "7:00AM" if n["title"] == "From" else "11:00PM"
                complete = value.upper().lstrip("0") == expected
            record("B6", n["title"] + " painted time " + value, n["w"], complete)
        if n["role"] == "AXButton" and n["title"] in ("What’s used", "What’s left"):
            # The art is above the swatch caption. Its number, percent and unit share a baseline.
            parts = [w for w in words_in(n) if (w["y"] + w["h"] / 2) * height < n["y"] + n["h"] * 0.62]
            ink_height = (max((w["y"] + w["h"] for w in parts), default=0)
                          - min((w["y"] for w in parts), default=0)) * height
            record("B6", n["title"] + " numeric line height (pt)", ink_height,
                   any(any(c.isdigit() for c in w["text"]) for w in parts) and 0 < ink_height <= 16)
        if n["id"] == "pds.table.chip":
            menu = next((m for m in nodes if m["role"] == "AXMenuButton" and m["x"] >= right(n)
                         and m["y"] < bottom(n) and bottom(m) > n["y"]), None)
            if menu:
                # At mid-height, walk from exposed card stock back into the solid capsule.
                cy = n["y"] + n["h"] / 2
                bg = color(right(n) + 2, cy)
                edge = next((right(n) + 1 - i / scale for i in range(round(n["w"] * scale / 2))
                             if max(abs(a-b) for a,b in zip(bg, color(right(n) + 1 - i / scale, cy))) >= 4), None)
                gap = menu["x"] - (edge + 1 / scale) if edge is not None else 0
                record("B11", "Painted capsule to window control (pt)", gap, gap >= 8)

    # The reminder editor starts collapsed. The switch reveals its disclosure,
    # and "Add Reminder" appears only after the user expands it.
    dependent_controls = (
        ("warmUp", lambda n: "active hours" in n["title"].lower()),
        ("notifications", lambda n: n["id"] == "notifications.reminders"),
    )
    for prefix, matches_control in dependent_controls:
        for state in ("enabled", "disabled"):
            if pose.startswith(f"{prefix}-{state}-"):
                present = any(matches_control(n) for n in nodes)
                record("Dependent controls", prefix + " " + state, int(present), present == (state == "enabled"))

    visible_nodes = [n for n in nodes if visible(n) and n["title"]]
    blocked_notifications = pose.startswith(("notifications-denied-", "notifications-unavailable-"))
    scope_chips = ("Weekly limits", "Billing periods", "5-hour limits")

    def matches_word(token, label):
        label = label.casefold()
        # A mark can be recognized as a digit. A partial number in the spoken
        # description is not evidence that this digit is painted on its own.
        if token.isdigit():
            return re.search(rf"\b{re.escape(token)}\b", label) is not None
        return token in label

    painted = []
    for word in words:
        token = word["text"].casefold().strip(".,:;()")
        if len(token) < 2 and not token.isdigit():
            continue
        box = {k: word[k] * (width if k in ("x", "w") else height) for k in ("x", "y", "w", "h")}
        # A gauge tick or icon stroke can be recognized as a lone "1". Painted digits
        # are wider than a quarter of their height, so a thinner box is artwork.
        if len(token) == 1 and box["w"] < box["h"] / 4:
            continue
        x, y = box["x"] + box["w"] / 2, box["y"] + box["h"] / 2
        containing = [n for n in visible_nodes if n["x"] <= x <= right(n) and n["y"] <= y <= bottom(n)]
        candidates = [
            n
            for n in containing
            if matches_word(token.replace("%", " percent"), n["title"])
            or matches_word(token, str(n.get("value", "")))
            or matches_word(token, n.get("placeholder", ""))
        ]
        # The scope chip outline can look like punctuation to OCR. Its AX frame
        # has a direct contrast check below, and recognized label words match above.
        overlaps_scope_chip = blocked_notifications and any(
            n["role"] == "AXCheckBox" and n["title"] in scope_chips
            and n["x"] < right(box) and right(n) > box["x"]
            and n["y"] < bottom(box) and bottom(n) > box["y"]
            for n in visible_nodes
        )
        if not candidates and not overlaps_scope_chip:
            # A compound Link/Button can expose its action instead of its painted text.
            candidates = [
                n
                for n in containing
                if (
                    n["role"] in ("AXButton", "AXLink", "AXRadioButton", "AXCheckBox", "AXTextField", "AXDateTimeArea")
                    or n["id"] == "pds.item"
                    or n["role"] == "AXGroup" and n["title"].endswith(" account")
                )
            ]
        if candidates:
            owner = min(candidates, key=lambda n: n["w"] * n["h"])
            painted.append(
                dict(box, role="Glyph", title=word["text"], enabled=owner["enabled"], parent=owner["parent"])
            )
    for heading in visible_nodes:
        if heading["title"] not in ("Pace · Models", "Pace · Model", "Pace · Month"):
            continue
        unit = heading["title"].split()[-1].upper()
        observed = [
            word["text"].upper()
            for word in words
            if heading["x"] <= (word["x"] + word["w"] / 2) * width <= right(heading)
            and heading["y"] <= (word["y"] + word["h"] / 2) * height <= bottom(heading)
        ]
        complete = any(unit in word for word in observed)
        record("B6", heading["title"] + " full unit painted", int(complete), complete)
    report["paintedText"] = painted
    disabled_labels = {}
    for n in nodes + painted:
        if n.get("id") == "pds.cell.blank":
            continue
        role = n["role"]
        scope_chip = blocked_notifications and role == "AXCheckBox" and n["title"] in scope_chips
        reminder_summary = blocked_notifications and role == "AXDisclosureTriangle" and n["title"] == "3 reminders"
        if (
            not visible(n, include_feather=False)
            or not (n["title"] or role == "AXDateTimeArea" and n.get("value"))
            or not reminder_summary and role not in (
                "Glyph",
                "AXDateTimeArea",
                "AXStaticText",
                "AXHeading",
                "AXLink",
                "AXRadioButton",
                "AXPopUpButton",
                "AXMenuButton",
                "AXButton",
                "AXCheckBox",
                "AXTextField",
            )
        ):
            continue
        # Empty editable fields have no rendered value. Named AX icons and switches
        # expose a spoken action, not a text label within their frame.
        if (
            role == "AXTextField"
            and not (n.get("value") or n.get("placeholder"))
            or role in ("AXButton", "AXMenuButton")
            and n["w"] < 32
        ):
            continue
        if role == "AXCheckBox" and not scope_chip and (
            n.get("subrole") == "AXSwitch" or (24 < n["w"] <= 55) or n["w"] <= 24 and n["enabled"]
        ):
            continue
        # Account names are inline, borderless fields. Insetting these tight AX
        # bounds clips the glyphs instead of removing a control outline.
        inline_name = role == "AXTextField" and n["title"].startswith("Account name for ")
        inset = 3 if not inline_name and role in (
            "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXButton", "AXTextField"
        ) else 0
        samples = []
        for y in range(round((n["y"] + inset) * scale), round((bottom(n) - inset) * scale)):
            for x in range(round((n["x"] + inset) * scale), round((right(n) - inset) * scale)):
                idx = (y * pw + x) * 3
                r, g, b = pixels[idx : idx + 3]
                samples.append(0.2126 * linear[r] + 0.7152 * linear[g] + 0.0722 * linear[b])
        if not samples:
            continue
        samples.sort()
        tail = len(samples) // 500
        substrate = samples
        if role == "Glyph":
            # Fast OCR fits its rectangles tightly around capitals. In those boxes the
            # median can be antialiased ink. Sample the adjacent substrate separately.
            surrounding = []
            for y in (round(n["y"] * scale) - 1, round(bottom(n) * scale)):
                if 0 <= y < ph:
                    for x in range(round(n["x"] * scale), round(right(n) * scale)):
                        idx = (y * pw + x) * 3
                        r, g, b = pixels[idx : idx + 3]
                        surrounding.append(0.2126 * linear[r] + 0.7152 * linear[g] + 0.0722 * linear[b])
            if surrounding:
                substrate = sorted(surrounding)
        bg = substrate[len(substrate) // 2] + 0.05
        ratio = max((samples[-1 - tail] + 0.05) / bg, bg / (samples[tail] + 0.05))
        minimum = 4.5 if n["enabled"] else 3
        record("B8", f"{n['title']} ({role}, {minimum}:1)", ratio, ratio >= minimum)
        if blocked_notifications and (role in ("AXStaticText", "AXHeading") or scope_chip or reminder_summary
                                      or n["title"] == "3 reminders" and role == "AXButton"):
            if not n["enabled"]:
                disabled_labels[n["title"]] = max(ratio, disabled_labels.get(n["title"], 0))

    if blocked_notifications:
        # Compare against the shared help ink on the same material and in the same appearance.
        # The upper tolerance allows for different letter shapes and the chip outline.
        reference = disabled_labels.get("Using very fast, or out of quota early.", 0)
        record("Disabled labels", "Pace help provides a contrast reference", reference, reference >= 3)
        expected = ("Applies to", "3 reminders", "ChatGPT", *scope_chips) if "-bottom-" in pose else (
            "Account activity", "Account sign-outs", "Accounts", "All accounts", "Pace"
        )
        for title in expected:
            record("Disabled labels", title + " has disabled accessibility state and measured ink",
                   int(title in disabled_labels), title in disabled_labels)
        for title, ratio in disabled_labels.items():
            record("Disabled labels", title + " uses disabled ink", ratio, 3 <= ratio <= reference * 1.25)



if __name__ == "__main__":
    data = json.load(sys.stdin)
    check(sys.argv[1], data)
    json.dump(data, sys.stdout, indent=2)
    sys.exit(2 if data["violations"] else 0)
