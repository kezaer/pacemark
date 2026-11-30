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


legacy = path.name.startswith(("header-standard-", "header-compact-"))
headings = [n for n in nodes if n["id"] == "popover.heading"]
check("Number of accessible headings with title and live count", sum(
    n["role"] == "AXHeading" and re.fullmatch(r"Pacemark, \d+ live", n["title"]) is not None for n in headings
), 1)
check("Header count", len(headings), 1)
cards = with_id("popover.cards")
settings = with_id("gearshape")
check("Window width (pt)", nodes[0]["w"], 750 if "-columns-" in path.name else 384)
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

if path.name.startswith("header-banked-resets-"):
    card = with_id("popover.card.codex#0")
    card_index = nodes.index(card)
    for account, expected_name in [("100", "100, Pro Lite"), ("200", "200, Pro"), ("Quiet", "Quiet, Plus")]:
        row = next(n for n in nodes if n["parent"] == card_index and n["title"] == f"{account} account")
        children = [n for n in nodes if n["parent"] == nodes.index(row)]
        check(f"{account} name and plan", sum(n["title"] == expected_name for n in children), 1)
        chips = [n for n in children if n["id"] == "ledger.bankedResets"]
        check(f"{account} chip count", len(chips), 0 if account == "Quiet" else 1)
    chips = [n for n in nodes if n["id"] == "ledger.bankedResets"]
    if len(chips) == 2:
        check("Difference between Codex chip leading edges (pt)", abs(chips[0]["x"] - chips[1]["x"]), 0, 0.5)

path.write_text(json.dumps(report, indent=2) + "\n")
