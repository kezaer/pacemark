"""Check footer, card viewport, and banked-reset geometry on the live popover fixture."""

import json
import re
import struct
import subprocess
import sys
from pathlib import Path

from layout_rules import capture_words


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


def measure_footer_ink(capture, window, buttons, cap_center):
    with capture.open("rb") as png:
        png.seek(16)
        width, height = struct.unpack(">II", png.read(8))
    scale = width / window["w"]
    pixels = subprocess.check_output(["magick", str(capture), "-colorspace", "gray", "-depth", "8", "gray:-"])
    if len(pixels) != width * height:
        raise ValueError("Unexpected footer capture size")
    first_y, last_y = round((cap_center - 8) * scale), round((cap_center + 8) * scale)
    bounds = []
    for button in buttons:
        center_x = button["x"] + button["w"] / 2
        first_x, last_x = round((center_x - 10) * scale), round((center_x + 11) * scale)
        ink = [(x, y) for y in range(first_y, min(height, last_y)) for x in range(first_x, min(width, last_x))
               if abs(pixels[y * width + x] - pixels[y * width + first_x - 2]) > 18]
        if not ink:
            raise ValueError(f"No painted {button['title']} symbol in the footer capture")
        bounds.append((min(y for _, y in ink) / scale, (max(x for x, _ in ink) + 1) / scale,
                       (max(y for _, y in ink) + 1) / scale))
    return bounds, 1 / scale


def check_painted_refresh(text, footer, refresh, window):
    capture = path.with_name(path.name.removesuffix(".check.json") + ".png")
    words = capture_words(capture)
    status_words = [word for word in words
                    if footer["x"] <= (word["x"] + word["w"] / 2) * window["w"] < refresh["x"]
                    and footer["y"] <= (word["y"] + word["h"] / 2) * window["h"] <= footer["y"] + footer["h"]]
    painted = " ".join(word["text"] for word in sorted(status_words, key=lambda word: word["x"]))
    report["footerOCR"] = painted

    # The AX tree can advance by one or more landings after the screenshot. Verify the
    # receipt total, allowing the painted completed count to be from an earlier frame.
    total = re.search(r"\bof (\d+)$", text)
    if total:
        match = re.search(rf"\b(\d+) of {total[1]}\b", painted, re.IGNORECASE)
        visible = match is not None and 0 <= int(match[1]) <= int(total[1])
        if visible:
            prefix = painted[:match.start()]
            visible = bool(re.search(r"\bRefreshing\b" if not legacy else r"[a-z]", prefix, re.IGNORECASE))
    elif text.startswith("Checking"):
        visible = re.search(r"\bChecking \d+ accounts?\b", painted, re.IGNORECASE) is not None
    else:
        visible = re.search(r"\bRefreshing\b", painted, re.IGNORECASE) is not None
    visible = visible and re.search(r"\b(?:ago|just now)\b", painted, re.IGNORECASE) is None
    check("Painted footer shows refresh progress", int(visible), 1)
    if not visible:
        report["violations"].append(f"Footer OCR read {painted!r} while AX reported {text!r}")


def descendants_of(parent):
    index = nodes.index(parent)
    return [n for n in nodes if n["parent"] == index]


def rendered_name_width(words, node, title):
    width, height = nodes[0]["w"], nodes[0]["h"]
    inside = sorted(
        (word for word in words
         if node["x"] <= (word["x"] + word["w"] / 2) * width <= right(node)
         and node["y"] <= (word["y"] + word["h"] / 2) * height <= node["y"] + node["h"]),
        key=lambda word: word["x"],
    )
    expected = title.split()
    for start in range(len(inside)):
        run = inside[start:start + len(expected)]
        if [word["text"] for word in run] == expected:
            return round((right(run[-1]) - run[0]["x"]) * width, 1)
    return 0


# The remembered fixture (DemoFixture.rememberedRecords): Work keeps both cached values; both of
# Studio's windows are past their reset, so it shows the two resets and no number.
REMEMBERED_READINGS = {"Work": (2, 0), "Studio": (0, 2)}


def check_banked_rows(expected, name_widths=None, fragment=0, remembered=False, status_titles=None):
    card = with_id(f"popover.card.codex#{fragment}")
    card_children = descendants_of(card)
    named_chips = []
    words = capture_words(path.with_name(path.name.replace(".check.json", ".png"))) if name_widths else []
    for title, identity, count in expected:
        rows = [n for n in card_children if n["title"] == f"{title} account"]
        check(f"{title} account row", len(rows), 1)
        if len(rows) != 1:
            continue
        children = descendants_of(rows[0])
        # A remembered row shows only its cached reading, never when it was read.
        check(f"{title} read-age label", sum("last read" in n["title"].lower() for n in children), 0)
        if remembered and title in REMEMBERED_READINGS:
            # At least the expected count where some are expected, none where none are.
            percents, resets = REMEMBERED_READINGS[title]
            found = sum(" percent " in n["title"] for n in children)
            check(f"{title} cached percentages", min(found, percents) if percents else found, percents)
            found = sum(n["title"].startswith("Reset ") for n in children)
            check(f"{title} passed-reset lines", min(found, resets) if resets else found, resets)
            check(f"{title} empty-state message", sum(n["title"] == "No retained reading" for n in children), 0)
        if status_titles and title in status_titles:
            check(f"{title} status message", sum(n["title"] == status_titles[title] for n in children), 1)
        names = [n for n in children if n["title"] == identity]
        check(f"{title} identity", len(names), 1)
        if names and name_widths and title in name_widths:
            minimum = name_widths[title]
            rendered = rendered_name_width(words, names[0], title)
            measurements.append({"label": f"{title} rendered name width (pt)", "value": rendered, "minimum": minimum})
            if rendered < minimum:
                report["violations"].append(f"{title} rendered name width: {rendered} pt, expected at least {minimum} pt")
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
            check(f"{title} chip-to-pace gap (pt)", reading["x"] - right(chip), 12, 0.5)
        elif not remembered:
            check(f"{title} reading", 0, 1)
    if named_chips:
        edges = [right(chip) for chip in named_chips]
        check(f"Difference between fragment {fragment} chip trailing edges (pt)", max(edges) - min(edges), 0, 0.5)
        return card["x"] + card["w"] - edges[0]


legacy = path.name.startswith(("footer-standard-", "footer-compact-"))
cards = with_id("popover.cards")
footer = with_id("popover.footer")
footer_content = footer if legacy else with_id("popover.footer.content")
refresh = with_id("popover.footer.refresh")
settings = with_id("popover.footer.settings")
quit_button = with_id("popover.footer.quit")
window = nodes[0]
side = 19 if legacy else 8

check("Accessible popover titles or live counts", sum(
    n["id"] == "popover.heading" or re.fullmatch(r"(?:Pacemark, )?\d+ live", n["title"]) is not None
    for n in nodes
), 0)
two_columns = "-columns-" in path.name or path.name.startswith("footer-banked-connected-")
check("Window width (pt)", window["w"], 750 if two_columns else 384)
check("Card viewport side inset (pt)", cards["x"], side, 0.5)
check("Card viewport trailing inset (pt)", window["w"] - right(cards), side, 0.5)
check("Card viewport top matches the sides (pt)", cards["y"], cards["x"], 0.5)
footer_bottom = window["h"] - footer_content["y"] - footer_content["h"]
footer_top = footer_content["y"] - cards["y"] - cards["h"]
if legacy:
    check("Footer bottom inset (pt)", footer_bottom, 19, 0.5)
    check("Card viewport to footer gap (pt)", footer_top, 20, 0.5)
else:
    status = with_id("popover.footer.status")
    capture = path.with_name(path.name.removesuffix(".check.json") + ".png")
    symbols, pixel = measure_footer_ink(capture, window, (refresh, settings, quit_button), status["capCenterY"])
    power_top, power_edge, power_bottom = symbols[-1]
    card_inset = 12
    card_frames = [node for node in nodes if node["id"].startswith("popover.card.")]
    leading_rail = min(card["x"] for card in card_frames) + card_inset
    trailing_rail = max(right(card) for card in card_frames) - card_inset
    check("Settings plate below the card viewport (pt)", footer_top, side, pixel)
    check("Settings plate above the shell bottom (pt)", footer_bottom, side, pixel)
    check("Difference between Settings plate gaps (pt)", footer_top - footer_bottom, 0, pixel)
    check("Settings plate and status cap centres (pt)", footer_content["y"] + footer_content["h"] / 2,
          status["capCenterY"], pixel)
    check("Footer text ink at the cards’ leading content rail (pt)", status["inkX"], leading_rail, pixel)
    check("Footer power ink at the cards’ trailing content rail (pt)", power_edge, trailing_rail, pixel)
    check("Footer power and status cap centres (pt)", (power_top + power_bottom) / 2, status["capCenterY"], pixel)
check("Header gear is absent", sum(n["id"] == "gearshape" for n in nodes), 0)
check("One Settings control inside the footer", sum(
    n["id"] == "popover.footer.settings" and n["parent"] == nodes.index(footer) for n in nodes
), 1)
for name, control in [("Refresh", refresh), ("Settings", settings), ("Quit", quit_button)]:
    check(f"{name} hit area width (pt)", control["w"], 40, 0.5)
    check(f"{name} hit area height (pt)", control["h"], 40, 0.5)
    if legacy:
        check(f"{name} vertical center in footer (pt)", control["y"] + control["h"] / 2,
              footer["y"] + footer["h"] / 2, 0.5)
    else:
        check(f"{name} hit area ends inside the popover (pt)", control["y"] + control["h"], window["h"], pixel)
check("Refresh immediately precedes Settings (pt)", settings["x"] - right(refresh), 4, 0.5)
check("Settings immediately precedes Quit (pt)", quit_button["x"] - right(settings), 4, 0.5)
check("Accessible Settings button", int(settings["title"] == "Settings" and settings["role"] == "AXButton"), 1)
check("Accessible Quit label", int(quit_button["title"] == "Quit Pacemark"), 1)
refreshing = "-refreshing-" in path.name
expected_label = "Refreshing" if refreshing else "Refresh"
check("Accessible Refresh label", int(refresh["title"] == expected_label), 1)
check("Refresh is enabled only while idle", int(refresh["enabled"]), int(not refreshing))
check("Settings remains enabled", int(settings["enabled"]), 1)

if "-short-" in path.name:
    check("Short window height (pt)", window["h"], 180, 0.5)
    overflowing = any(n["id"].startswith("popover.card.") and n["y"] + n["h"] > footer["y"] for n in nodes)
    if "-bottom-" not in path.name:
        check("Cards exceed the short viewport", int(overflowing), 1)

if refreshing:
    status = with_id("popover.footer.status")
    text = status["title"]
    progress = (text.startswith("Refreshing") or re.fullmatch(r"Checking \d+ accounts?…", text)
                or (legacy and re.fullmatch(r".+, \d+ of \d+", text)))
    check("In-flight footer shows refresh progress", int(bool(progress)), 1)
    check("Refresh receipt is static text", int(status["role"] == "AXStaticText"), 1)
    check_painted_refresh(text, footer, refresh, window)
elif "-setup-" in path.name:
    status = with_id("popover.footer.status")
    expected = "Sign in to Codex to begin" if legacy else "1 needs sign-in"
    check("Setup status owns the footer", int(status["title"] == expected), 1)
    # AX keeps the full title even when SwiftUI truncates the visible line.
    if legacy:
        check("Full Codex setup sentence fits (pt)", min(status["w"], 131), 131, 0.5)
elif "-single-" in path.name or "-short-" in path.name:
    status = with_id("popover.footer.status")
    check("Footer shows a freshness stamp", int("ago" in status["title"] or "just now" in status["title"].lower()), 1)

if path.name.startswith("footer-banked-resets-"):
    check_banked_rows([("100", "100, Pro Lite", "4"), ("200", "200, Pro", "4"),
                       ("Quiet", "Quiet, Plus", "12"), ("No credits", "No credits, Plus", None)])
elif path.name.startswith("footer-banked-connected-"):
    check("Connected Codex card width (pt)", with_id("popover.card.codex#0")["w"], 363)
    check_banked_rows(
        [("100", "100, Connected", "4"), ("QA", "QA, Connected", "4"),
         ("Release", "Release", "99+"), ("Build", "Build, Pro Lite", None)],
        name_widths={"100": 21, "QA": 16, "Release": 40, "Build": 26},
        status_titles={"Build": "Checking usage…"},
    )
elif path.name.startswith("footer-banked-names-"):
    email = "platform-operations@example.com"
    check_banked_rows(
        [("billing-team", "billing-team, Pro", "4"), ("Account 15", "Account 15", "12"),
         (email, email, "3"), ("QA", "QA, Pro Lite", "6"), ("Customer Ops", "Customer Ops, Pro", None)],
        # Minimum ink widths allow for the difference between Vision's fast and accurate bounds.
        name_widths={"billing-team": 69, "Account 15": 63, "QA": 16, "Customer Ops": 83},
    )
elif path.name.startswith("footer-banked-remembered-"):
    check_banked_rows([("Work", "Work, Pro", "12"), ("Studio", "Studio, Plus", None)], remembered=True)
elif path.name.startswith("footer-banked-columns-"):
    left = check_banked_rows([("100", "100, Stale", "4"), ("200", "200, Pro", "4")])
    right_offset = check_banked_rows([("QA", "QA, Pro Lite", "6"), ("billing-team", "billing-team", "12")], fragment=1)
    if left is not None and right_offset is not None:
        check("Shared trailing chip inset in split Codex cards (pt)", right_offset - left, 0, 0.5)

path.write_text(json.dumps(report, indent=2) + "\n")
