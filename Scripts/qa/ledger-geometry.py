"""Snapshot adjacent vertical gaps from the Ledger's rendered accessibility frames."""

from collections import defaultdict
import json
from pathlib import Path
import sys


def bottom(node):
    return node["y"] + node["h"]


def snapshot(nodes):
    children = defaultdict(list)
    for index, node in enumerate(nodes):
        children[node["parent"]].append(index)

    def descendants(index):
        for child in children[index]:
            yield child, nodes[child]
            yield from descendants(child)

    def find(identifier):
        return next(node for node in nodes if node["id"] == identifier)

    gaps = {}

    def record(label, distance):
        gaps[label] = round(distance, 2)

    def adjacent(label, upper, lower):
        record(label, lower["y"] - bottom(upper))

    window = nodes[0]
    footer = find("popover.footer")
    footer_text = find("popover.footer.status")
    cards = [(i, n) for i, n in enumerate(nodes) if n["id"].startswith("popover.card.")]
    if not cards:
        raise ValueError("No rendered Ledger cards")
    columns = defaultdict(list)
    for index, card in cards:
        columns[card["x"]].append((index, card))
    summary = next((node for node in nodes if node["id"] == "ledger.summary"), None)
    if summary:
        record("Popover top → summary", summary["y"] - window["y"])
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
            if piece == 0:
                record(f"Column {column}: popover top → first header", header["y"] - window["y"])
            record(f"{name}: card top → header", header["y"] - card["y"])
            rows = [(i, node) for i, node in leaves if node["id"] == "ledger.spend.row"
                    or (node["role"] == "AXGroup" and node["title"].endswith(" account"))]
            if not rows:
                raise ValueError(f"No rendered rows in {name}")
            last = header
            for row_number, (row_index, row) in enumerate(rows, 1):
                prefix = f"{name}: row {row_number}"
                adjacent(prefix + (" after header" if row_number == 1 else " after previous row"), last, row)
                last = row
                items = [node for _, node in descendants(row_index) if node["role"] == "AXStaticText"]
                identity = items[0]
                if row_number == 1:
                    record(f"{name}: header → first name (line centres)",
                           identity["y"] + identity["h"] / 2 - header["y"] - header["h"] / 2)
                last_line = identity
                detail = [node for node in items if node["id"] in ("ledger.account.detailLabel", "ledger.account.helpLine")]
                for line_number, line in enumerate(sorted(detail, key=lambda n: n["y"]), 1):
                    adjacent(f"{prefix}: line {line_number} after previous line", last_line, line)
                    last_line = line
                record(f"{prefix}: last line → row bottom", bottom(row) - bottom(last_line))
            record(f"{name}: last row → card bottom", bottom(card) - bottom(last))
        adjacent(f"Column {column}: last card → footer", previous, footer)
        adjacent(f"Column {column}: last card → footer text", previous, footer_text)
    record("Footer top → text", footer_text["y"] - footer["y"])
    record("Footer bottom → popover bottom", bottom(window) - bottom(footer))
    return gaps


if __name__ == "__main__":
    report = json.loads(Path(sys.argv[1]).read_text())
    print(json.dumps(snapshot(report["geometry"]), indent=2, ensure_ascii=False))
