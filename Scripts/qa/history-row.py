"""Measured height check for the Forget History row (PR #9 fix round 2, L3).

The row follows the pace tolerance card's footer rhythm: its content is as tall as the
"Reset to Default" footer's, its text is centred on its button, it sits one divider and two
8 pt paddings below Reset Colors, and its button shares the footer buttons' trailing edge.
"""
import json
import sys
from pathlib import Path

TOLERANCE = 1.0
FOOTER_GAP = 17.0  # 8 pt padding + 1 pt divider + 8 pt padding


def frame(entries, *, ident=None, prefixes=()):
    for entry in entries:
        if ident and entry["id"] == ident:
            return entry
        if prefixes and entry["role"] == "AXStaticText" and entry["title"].startswith(prefixes):
            return entry
    raise SystemExit(f"missing {ident or prefixes[0]}")


def row(text, button):
    top = min(text["y"], button["y"])
    bottom = max(text["y"] + text["h"], button["y"] + button["h"])
    return top, bottom


report = Path(sys.argv[1])
geometry = json.loads(report.read_text())["geometry"]
footer_text = frame(geometry, prefixes=("Halfway through a cycle",))
footer_button = frame(geometry, ident="general.resetPaceTolerance")
colors_button = frame(geometry, ident="general.restorePaceColors")
history_text = frame(geometry, prefixes=("Usage history is kept", "Couldn’t erase usage history"))
history_button = frame(geometry, ident="general.forgetHistory")
footer = row(footer_text, footer_button)
history = row(history_text, history_button)
checks = {
    "row height vs footer (pt)": abs((history[1] - history[0]) - (footer[1] - footer[0])),
    "text centred on button (pt)": abs((history_text["y"] + history_text["h"] / 2) - (history_button["y"] + history_button["h"] / 2)),
    "gap below Reset Colors vs 17 pt (pt)": abs((history[0] - colors_button["y"] - colors_button["h"]) - FOOTER_GAP),
    "trailing edge vs footer button (pt)": abs((history_button["x"] + history_button["w"]) - (footer_button["x"] + footer_button["w"])),
}
failures = [f"{label}: {value:.2f}" for label, value in checks.items() if value > TOLERANCE]
print(f"{report.name}: " + ", ".join(f"{label} {value:.2f}" for label, value in checks.items()))
if failures:
    print("Forget History row out of rhythm: " + "; ".join(failures), file=sys.stderr)
    sys.exit(1)
