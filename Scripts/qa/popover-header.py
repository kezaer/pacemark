"""Check header and banked-reset geometry on the live popover fixture."""

import json
import re
import sys
from pathlib import Path


path = Path(sys.argv[1])
report = json.loads(path.read_text())
nodes = report["geometry"]
measurements = report.setdefault("measurements", [])


def check(label, value, expected, tolerance=0):
    measurements.append({"label": label, "value": value, "expected": expected, "tolerance": tolerance})
    if abs(value - expected) > tolerance:
        report["violations"].append(f"{label}: {value}, expected {expected} ± {tolerance}")


def with_id(identifier):
    return next(n for n in nodes if n["id"] == identifier)


def right(item):
    return item["x"] + item["w"]


def descendants_of(parent):
    index = nodes.index(parent)
    return [n for n in nodes if n["parent"] == index]


def check_banked_rows(expected, label_widths=None, fragment=0, remembered=False):
    card = with_id(f"popover.card.codex#{fragment}")
    card_children = descendants_of(card)
    named_chips = []
    status_starts = []
    for title, identity, count in expected:
        rows = [n for n in card_children if n["title"] == f"{title} account"]
        check(f"{title} account row", len(rows), 1)
        if len(rows) != 1:
            continue
        children = descendants_of(rows[0])
        status = [n for n in children if n["title"].startswith("Last read")]
        if remembered:
            check(f"{title} last-read label", len(status), 1)
            if status:
                status_starts.append(status[0]["x"])
        names = [n for n in children if n["title"] == identity]
        check(f"{title} identity", len(names), 1)
        if names and label_widths and title in label_widths:
            required = label_widths[title]
            check(f"{title} full label width (pt)", min(names[0]["w"], required), required, 0.5)
        chips = [n for n in children if n["id"] == "ledger.bankedResets"]
        check(f"{title} chip count", len(chips), int(count is not None))
        if count is None or len(chips) != 1:
            continue
        chip = chips[0]
        named_chips.append(chip)
        check(f"{title} full credit count", int(chip["title"] == count), 1)
        if names:
            check(f"{title} identity-to-chip gap (pt)", min(chip["x"] - right(names[0]), 8), 8, 0.5)
        reading = next((n for n in children if " percent " in n["title"]), None)
        if reading is not None:
            check(f"{title} chip-to-pace gap (pt)", reading["x"] - right(chip), 8, 0.5)
        elif remembered and status:
            check(f"{title} chip-to-status gap (pt)", min(status[0]["x"] - right(chip), 8), 8, 0.5)
        else:
            check(f"{title} reading", 0, 1)
    if status_starts:
        check("Difference between Last read leading edges (pt)", max(status_starts) - min(status_starts), 0, 0.5)
    if named_chips:
        edges = [right(chip) for chip in named_chips]
        check(f"Difference between fragment {fragment} chip trailing edges (pt)", max(edges) - min(edges), 0, 0.5)
        return card["x"] + card["w"] - edges[0]


legacy = path.name.startswith(("header-standard-", "header-compact-"))
headings = [n for n in nodes if n["id"] == "popover.heading"]
check("Number of accessible headings with title and live count", sum(
    n["role"] == "AXHeading" and re.fullmatch(r"Pacemark, \d+ live", n["title"]) is not None for n in headings
), 1)
check("Header count", len(headings), 1)
cards = with_id("popover.cards")
settings = with_id("gearshape")
two_columns = "-columns-" in path.name or path.name.startswith("header-banked-connected-")
check("Window width (pt)", nodes[0]["w"], 750 if two_columns else 384)
check("Card viewport top (pt)", cards["y"], 62 if legacy else 50, 0.5)
check("Settings hit area top (pt)", settings["y"], 11 if legacy else 6, 0.5)
check("Settings hit area trailing inset (pt)", nodes[0]["w"] - settings["x"] - settings["w"], 11 if legacy else 4, 0.5)
if not legacy:
    refresh = with_id("arrow.clockwise")
    check("Refresh hit area top (pt)", refresh["y"], 6, 0.5)
    check("Refresh to Settings offset (pt)", settings["x"] - refresh["x"], 32, 0.5)

if headings:
    heading = headings[0]
    # Ledger exposes a padded card item. Compatibility layouts use the 13pt card inset.
    leading = cards["x"] + 13 if legacy else with_id("pds.item")["x"]
    check("Title offset from card content (pt)", heading["x"] - leading, 0, 0.5)
    check("Heading height (pt)", heading["h"], 24 if legacy else 18, 0.5)
    check("Heading top (pt)", heading["y"], 23 if legacy else 17, 0.5)

if legacy and "-scroll-" in path.name:
    count = [n for n in nodes if n["title"] == "62 of 62"]
    check("Number of refresh count labels", len(count), 1)
    if count:
        check("Unclipped refresh count width (pt)", count[0]["w"], 45, 0.5)

if path.name.startswith("header-banked-resets-"):
    check_banked_rows([("100", "100, Pro Lite", "4"), ("200", "200, Pro", "4"),
                       ("Quiet", "Quiet, Plus", "12"), ("No credits", "No credits, Plus", None)])
elif path.name.startswith("header-banked-connected-"):
    check("Connected Codex card width (pt)", with_id("popover.card.codex#0")["w"], 359)
    check_banked_rows([("100", "100, Connected", "4"), ("QA", "QA, Connected", "4")],
                      label_widths={"100": 109, "QA": 104})
elif path.name.startswith("header-banked-names-"):
    email = "platform-operations@example.com"
    check_banked_rows(
        [("billing-team", "billing-team", "4"), ("Account 15", "Account 15", "12"),
         (email, email, "3"), ("QA", "QA, Pro Lite", "6"), ("Customer Ops", "Customer Ops, Pro", None)],
        # Rounded widths of the full labels at the Ledger fonts, including their disclosure and plan padding.
        label_widths={"billing-team": 93, "Account 15": 88, "QA": 88, "Customer Ops": 138},
    )
elif path.name.startswith("header-banked-remembered-"):
    check_banked_rows([("Work", "Work, Pro", "12"), ("Studio", "Studio, Plus", None)], remembered=True)
elif path.name.startswith("header-banked-columns-"):
    left = check_banked_rows([("100", "100, Stale", "4"), ("200", "200, Pro", "4")])
    right_offset = check_banked_rows([("QA", "QA, Pro Lite", "6"), ("billing-team", "billing-team", "12")], fragment=1)
    if left is not None and right_offset is not None:
        check("Shared trailing chip inset in split Codex cards (pt)", right_offset - left, 0, 0.5)

path.write_text(json.dumps(report, indent=2) + "\n")
