"""Snapshot vertical gaps and verify optical centring from rendered Ledger geometry."""

from collections import defaultdict
import argparse
import json
from pathlib import Path
import re
import sys
from layout_rules import LEDGER_RHYTHM_POSES, card_header_spacing, ledger_rhythm_measurements

CHIP_IDS = {
    "ledger.account.badge": "badge",
    "ledger.account.plan": "plan",
    "ledger.bankedResets": "banked reset",
}
CHIP_CENTRE = " centre relative to name cap centre"
NAME_INK_RAILS = (": header cap top → first name cap top", ": header cap top → first name baseline")
# Allow only rounding to two decimal places for distances between the text rails.
NAME_INK_TOLERANCE = 0.02


def bottom(node):
    return node["y"] + node["h"]

def right(node):
    return node["x"] + node["w"]


def snapshot(nodes, fixture):
    children = defaultdict(list)
    for index, node in enumerate(nodes):
        children[node["parent"]].append(index)

    def descendants(index):
        for child in children[index]:
            yield child, nodes[child]
            yield from descendants(child)

    def find(identifier):
        node = next((node for node in nodes if node["id"] == identifier), None)
        if node is None:
            raise ValueError(f"Missing {identifier} in {fixture}")
        return node

    gaps = {}

    def record(label, distance):
        gaps[label] = round(distance, 2)

    def adjacent(label, upper, lower):
        record(label, lower["y"] - bottom(upper))

    window = nodes[0]
    viewport = find("popover.cards")
    footer = find("popover.footer.content")
    footer_text = find("popover.footer.status")
    cards = [(i, n) for i, n in enumerate(nodes) if n["id"].startswith("popover.card.")]
    if not cards:
        raise ValueError("No rendered Ledger cards")
    card_left = min(card["x"] for _, card in cards)
    card_right = max(right(card) for _, card in cards)
    record("Popover left → card viewport", viewport["x"] - window["x"])
    record("Card viewport right → popover right", right(window) - right(viewport))
    columns = defaultdict(list)
    for index, card in cards:
        columns[card["x"]].append((index, card))
    summary = next((node for node in nodes if node["id"] == "ledger.summary"), None)
    if summary:
        record("Popover top → summary", summary["y"] - window["y"])
        record("Summary height", summary["h"])
    if fixture == "ledger-groups" and not summary:
        raise ValueError("Missing summary strip")
    if fixture == "banked-connected":
        if len(columns) != 2:
            raise ValueError("Expected two Ledger columns")
        left, right_column = [pieces[0][1] for _, pieces in sorted(columns.items())]
        record("Horizontal column gap", right_column["x"] - right(left))
    if fixture == "reset-feedback":
        find("ledger.resetError")
    if fixture == "capability-failure":
        find("ledger.capabilityRecovery")
    if fixture == "sign-in" and not any(n["id"] == "ledger.account.status" and n["h"] > 14.5 for n in nodes):
        raise ValueError("Expected a wrapped no-reading sign-in row")

    signed_out_actions = 0
    spend_actions = 0
    column_names = defaultdict(list)
    header_offsets = []
    for column, (_, pieces) in enumerate(sorted(columns.items()), 1):
        previous = None
        for piece, (index, card) in enumerate(sorted(pieces, key=lambda pair: pair[1]["y"])):
            name = card["id"].removeprefix("popover.card.")
            if previous:
                adjacent(f"{name}: preceding card bottom → card top", previous, card)
            elif summary:
                adjacent(f"Column {column}: summary bottom → first card", summary, card)
            else:
                record(f"Column {column}: popover top → first card", card["y"] - window["y"])
            previous = card

            leaves = list(descendants(index))
            header = next(node for _, node in leaves if node["id"] == "pds.card.title")
            spacing = card_header_spacing(card, [nodes[i] for i in children[index]])
            if not spacing:
                raise ValueError(f"{name}: missing B9 header padding measurement")
            _, above, below = spacing
            header_offsets.append((name, header["x"] - card["x"]))
            record(f"{name}: padding above header (B9)", above)
            record(f"{name}: padding below header (B9)", below)
            if min(above, below) < 7.5 or abs(above - below) > 1:
                raise ValueError(f"{name}: uneven or cramped header padding ({above:g}, {below:g} pt)")
            if piece == 0:
                record(f"Column {column}: popover top → first header", header["y"] - window["y"])
            record(f"{name}: card top → header", header["y"] - card["y"])
            record(f"{name}: card height", card["h"])
            rows = [(i, node) for i, node in leaves if node["id"] == "ledger.spend.row"
                    or (node["role"] == "AXGroup" and node["title"].endswith(" account"))]
            if not rows:
                raise ValueError(f"No rendered rows in {name}")
            last = header
            for row_number, (row_index, row) in enumerate(rows, 1):
                prefix = f"{name}: row {row_number}"
                record(f"{prefix}: row height", row["h"])
                adjacent(prefix + (" after header" if row_number == 1 else " after previous row"), last, row)
                last = row
                row_children = [node for _, node in descendants(row_index)]
                items = [node for node in row_children if node["role"] == "AXStaticText"]
                chips = [node for node in row_children if node["id"] in CHIP_IDS]
                # Spend rows are checked like account rows: same name, chips and help line.
                identity = next((node for node in items if node["id"] == "ledger.account.name"), None)
                if identity is None or "capCenterY" not in identity:
                    raise ValueError(f"{prefix}: missing rendered account name cap centre")
                if row_number == 1:
                    record(f"{name}: header cap top → first name cap top", identity["capTopY"] - header["capTopY"])
                    record(f"{name}: header cap top → first name baseline", identity["baselineY"] - header["capTopY"])
                for chip in chips:
                    label = CHIP_IDS[chip["id"]]
                    record(f"{prefix}: {label}{CHIP_CENTRE}",
                           chip["y"] + chip["h"] / 2 - identity["capCenterY"])
                if row_number == len(rows) and chips:
                    record(f"{name}: last name chip relative to row bottom",
                           max(map(bottom, chips)) - bottom(row))
                ink = identity.get("inkX", identity["x"])
                column_names[column].append((prefix, ink, row["id"] == "ledger.spend.row"))
                if row["id"] == "ledger.spend.row":
                    # Like an account awaiting sign-in, the action sits at the trailing edge,
                    # centred on the whole row (name line plus its explanation).
                    action = next((node for node in row_children if node["role"] == "AXButton"), None)
                    help_text = next((node for node in items if node["id"] == "ledger.account.helpLine"), None)
                    if help_text:
                        record(f"{prefix}: help line leading edge relative to name ink",
                               help_text.get("inkX", help_text["x"]) - ink)
                    if action:
                        offset = action["y"] + action["h"] / 2 - (row["y"] + row["h"] / 2)
                        record(f"{prefix}: action centre relative to row centre", offset)
                        if abs(offset) > 1:
                            raise ValueError(f"{prefix}: spend action is {offset:g} pt off the row centre")
                        if help_text and action["x"] < help_text["x"] + help_text["w"] - 0.5:
                            raise ValueError(f"{prefix}: spend action overlaps its explanation")
                        spend_actions += 1
                record(f"{prefix}: row top → name centre", identity["y"] + identity["h"] / 2 - row["y"])
                last_line = identity
                detail = [node for node in items if node["id"] in (
                    "ledger.account.detailLabel", "ledger.account.helpLine", "ledger.resetError"
                )]
                status = next((node for node in items if node["id"] == "ledger.account.status"), None)
                if status:
                    if status["y"] < row["y"] - 0.5 or bottom(status) > bottom(row) + 0.5:
                        raise ValueError(f"{prefix}: status extends outside its row")
                    record(f"{prefix}: status height", status["h"])
                    record(f"{prefix}: row top → status", status["y"] - row["y"])
                next_ink = detail + ([status] if status and status["y"] >= bottom(identity) else [])
                if row_number < len(rows):
                    next_ink.append(rows[row_number][1])
                for chip in chips:
                    for lower in next_ink:
                        if chip["x"] < right(lower) and lower["x"] < right(chip) and bottom(chip) > lower["y"]:
                            raise ValueError(f"{prefix}: {CHIP_IDS[chip['id']]} overlaps the next line")
                for line_number, line in enumerate(sorted(detail, key=lambda n: n["y"]), 1):
                    adjacent(f"{prefix}: line {line_number} after previous line", last_line, line)
                    last_line = line
                    if line["title"] == "Signed out · showing last reading":
                        actions = [node for node in row_children if node["role"] in ("AXButton", "AXMenuButton")
                                   and node["y"] < bottom(line) and bottom(node) > line["y"]]
                        if actions:
                            signed_out_actions += 1
                            gap = min(node["x"] for node in actions) - right(line)
                            record(f"{prefix}: signed-out message → first action", gap)
                            if gap < 3.5:
                                raise ValueError(f"{prefix}: signed-out message has only {gap:g} pt of action clearance")
                record(f"{prefix}: last line → row bottom", bottom(row) - bottom(last_line))
            record(f"{name}: last row → card bottom", bottom(card) - bottom(last))
        # Every name in a column, spend names included, shares one ink x.
        reference = next((ink for _, ink, spend in column_names[column] if not spend), None)
        for prefix, ink, spend in column_names[column]:
            if spend and reference is not None:
                record(f"{prefix}: name ink x relative to account names", ink - reference)
        if bottom(previous) > bottom(viewport) + 0.5:
            record(f"Column {column}: content below viewport", bottom(previous) - bottom(viewport))
        else:
            adjacent(f"Column {column}: last card → footer", previous, footer)
            adjacent(f"Column {column}: last card → footer text", previous, footer_text)
    for label, offset in header_offsets[1:]:
        record(f"{label}: header title x relative to {header_offsets[0][0]}", offset - header_offsets[0][1])
    adjacent("Card viewport → footer content", viewport, footer)
    record("Footer top → text", footer_text["y"] - footer["y"])
    record("Footer content height", footer["h"])
    record("Footer bottom → popover bottom", bottom(window) - bottom(footer))
    record("Card viewport → footer cap top", footer_text["capTopY"] - bottom(viewport))
    record("Footer baseline → popover bottom", bottom(window) - footer_text["baselineY"])
    record("Footer status cap centre relative to plate centre", footer_text["capCenterY"] - footer["y"] - footer["h"] / 2)
    record("Footer text ink relative to card leading edge", footer_text["inkX"] - card_left)
    record("Footer Quit hit right relative to card trailing edge", right(find("popover.footer.quit")) - card_right)
    card_controls = [node for index, _ in cards for _, node in descendants(index)
                     if node["enabled"] and node["role"] in ("AXButton", "AXMenuButton")]
    for identifier in ("refresh", "settings", "quit"):
        control = find(f"popover.footer.{identifier}")
        record(f"Footer {identifier} hit height", control["h"])
        record(f"Footer {identifier} centre relative to content", control["y"] + control["h"] / 2 - footer["y"])
        for card_control in card_controls:
            if (max(control["x"], card_control["x"]) < min(right(control), right(card_control))
                    and max(control["y"], card_control["y"], viewport["y"])
                    < min(bottom(control), bottom(card_control), bottom(viewport))):
                raise ValueError(f"Footer {identifier} target overlaps {card_control['title']} in {fixture}")
    if fixture == "ledger-rhythm" and signed_out_actions == 0:
        raise ValueError("Expected recovery actions alongside the signed-out message")
    if fixture == "spend-states":
        spend_chips = [label for label in gaps if label.startswith("spend#0: row") and CHIP_CENTRE in label]
        if not spend_chips:
            raise ValueError("Expected status chips on the spend rows")
        if not spend_actions:
            raise ValueError("Expected a recovery action on a spend row")
    if fixture == "ledger-chip-centering":
        expected = (("claude", "plan"), ("codex", "plan"), ("codex", "banked reset"),
                    ("grok", "plan"), ("antigravity", "badge"))
        for provider, chip in expected:
            if f"{provider}#0: row 1: {chip}{CHIP_CENTRE}" not in gaps:
                raise ValueError(f"Missing {provider} {chip} in {fixture}")
    return gaps


ALIGNED = (": name ink x relative to account names", ": help line leading edge relative to name ink")
HEADER_ALIGNED = re.compile(r": header title x relative to ")


def centred_chips(measurements, scale):
    return [f"{label}: off-centre by {delta:g} pt at {scale}x"
            for label, delta in measurements.items()
            if label.endswith(CHIP_CENTRE) and abs(delta) > 1 / scale]


def aligned(measurements, scale):
    """Spend names share the account name x, card titles share one x, help lines start at the name."""
    return [f"{label}: misaligned by {delta:g} pt at {scale}x"
            for label, delta in measurements.items()
            if (label.endswith(ALIGNED) or HEADER_ALIGNED.search(label)) and abs(delta) > 1 / scale]


def compare_rhythm(before, after, scale):
    """Guard the rendered card rhythm against a capture of the main-branch layout."""
    pitch = re.compile(r": (header → first name \(line centres\)|row \d+(: row height|: row top → name centre|"
                       r" after (header|previous row)|: line \d+ after previous line|: last line → row bottom))$")
    pixel = 1 / scale
    failures = []
    for label, original in before.items():
        if label.endswith(NAME_INK_RAILS) or pitch.search(label):
            tolerance = NAME_INK_TOLERANCE if label.endswith(NAME_INK_RAILS) else pixel
            if label not in after or abs(after[label] - original) > tolerance:
                failures.append(f"{label}: main {original:g} pt, measured {after.get(label)} pt")
        if label.endswith(": card height"):
            card = label.removesuffix(": card height")
            if label not in after:
                failures.append(f"Missing {label}")
                continue
            inset = f"{card}: last row → card bottom"
            chip = after.get(f"{card}: last name chip relative to row bottom")
            allowance = max(0, 12 + chip - before[inset]) if chip is not None else 0
            if abs(after[label] - original - allowance) > pixel:
                failures.append(f"{label}: main {original:g} pt + {allowance:g} pt allowance, measured {after[label]:g} pt")
    return failures


def compare(expected, actual, scale):
    failures = (centred_chips(expected, scale) + centred_chips(actual, scale)
                + aligned(expected, scale) + aligned(actual, scale))
    failures += [f"Missing measurement: {label}" for label in expected if label not in actual]
    failures += [f"Unexpected measurement: {label}" for label in actual if label not in expected]
    failures += [f"{label}: expected {value:g} pt, measured {actual[label]:g} pt"
                 for label, value in expected.items() if label in actual
                 and abs(value - actual[label]) > (NAME_INK_TOLERANCE if label.endswith(NAME_INK_RAILS) else 0.5)]
    for failure in failures:
        print(failure, file=sys.stderr)
    return bool(failures)


if __name__ == "__main__":
    args = argparse.ArgumentParser()
    args.add_argument("report", type=Path)
    args.add_argument("--fixture")
    args.add_argument("--compare", type=Path)
    args.add_argument("--rhythm-against", type=Path, help="Check card rhythm against a main-branch AX report")
    args.add_argument("--scale", type=int, choices=(1, 2), default=2)
    options = args.parse_args()
    report = json.loads(options.report.read_text())
    if options.compare:
        sys.exit(compare(json.loads(options.compare.read_text()), report, options.scale))
    measurements = snapshot(report["geometry"], options.fixture)
    failures = centred_chips(measurements, options.scale) + aligned(measurements, options.scale)
    if options.fixture in LEDGER_RHYTHM_POSES:
        for result in ledger_rhythm_measurements(report["geometry"], options.fixture, options.scale):
            label, (value,) = result["rule"], result["points"]
            measurements[label] = value
            if not result["pass"]:
                failures.append(f"{label}: measured {value:g} pt at {options.scale}x")
    if options.rhythm_against:
        baseline = json.loads(options.rhythm_against.read_text())
        failures += compare_rhythm(snapshot(baseline["geometry"], options.fixture), measurements, options.scale)
    for label, target in (("Popover left → card viewport", 8), ("Card viewport right → popover right", 8),
                          ("Card viewport → footer content", 8), ("Footer bottom → popover bottom", 8),
                          ("Footer status cap centre relative to plate centre", 0),
                          ("Footer text ink relative to card leading edge", 12),
                          ("Footer Quit hit right relative to card trailing edge", 0)):
        if abs(measurements[label] - target) > 1 / options.scale:
            failures.append(f"{label}: expected {target} pt, measured {measurements[label]:g} pt")
    if failures:
        sys.exit("\n".join(failures))
    print(json.dumps(measurements, indent=2, ensure_ascii=False))
