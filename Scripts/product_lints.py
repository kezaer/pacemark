"""Source checks for product behavior that is difficult to observe in a fixture."""

from collections import Counter
from pathlib import Path
import re

from swift_copy import swift_lexemes


UI = Path("Sources/PacemarkApp/UI")
LEDGER = UI / "Ledger"
POPOVER = UI / "PopoverView.swift"
MARK = re.compile(r"\b(?:ProviderLogoView|SettingsAppIcon|PacemarkMark|PacemarkIcon|ProviderMarkView|BrandMark)\s*\(")
DISCLOSURE = re.compile(
    r"\b(?:\w*DisclosureGroup|(?:is|show)?(?:expanded|collapsed)\w*|show(?:More|Details)"
    r"|(?:expand|collapse|toggleExpansion)(?:Account|Row|Window|Quota|Limit)\w*)\b", re.I
)
NAME_WRITE = re.compile(
    r"\b(?:setMeterLabel|renameAccount|writeAccountName|renameRememberedAccount|renameRemembered|"
    r"setBorrowedMenuBarBadge|setMenuBarBadge|addExternalCodexHome)\s*\("
    r"|\b(?:menuBarAccountBadges|menuBarBadges|menuBarLabel|customName|customLabel|userLabels?|"
    r"userNames?|nameOverride|labelOverride|hasAssignedLabel)(?:\s*\[[^\]]+\])?\s*=(?!=)"
    r"|\.\s*labels\s*\[[^\]]+\]\s*=(?!=)"
    r"|\.label\s*=(?!=)"
)
HEADER_ASSET = re.compile(
    r'\b(?:Image|NSImage)\s*\(\s*(?:(?:named|decorative):\s*)?"[^"\n]*(?:logo|icon|brand|mark)[^"\n]*"', re.I
)


def source_code(source):
    # Preserve offsets across multiline calls and assignments.
    chunks = []
    offset = 0
    for token in swift_lexemes(source):
        chunks.append(source[offset:token.start])
        chunks.append(re.sub(r"[^\n]", " ", source[token.start:token.end]))
        offset = token.end
    return "".join(chunks) + source[offset:]


def violations(path, source):
    code = source_code(source)
    rules = [("user-name-write", NAME_WRITE, code)]
    if path == POPOVER or path.is_relative_to(LEDGER):
        rules.append(("popover-disclosure", DISCLOSURE, code))
    if path in {POPOVER, LEDGER / "LedgerChrome.swift", UI / "SettingsPanes.swift",
                UI / "SettingsView.swift", UI / "SettingsSidebar.swift"} or path.is_relative_to(UI / "Settings"):
        rules.append(("shell-mark", MARK, code))
        for match in HEADER_ASSET.finditer(source):
            if code[match.start():].startswith(("Image", "NSImage")):
                yield "shell-mark", match.start()

    for rule, pattern, search in rules:
        for match in pattern.finditer(search):
            if rule == "popover-disclosure" and match[0].lower() == "expandaccountshorizontally":
                continue
            if rule == "user-name-write":
                prefix = code[:match.start()].rsplit("\n", 1)[-1]
                if re.search(r"\b(?:func|let|var)\s+$|\bself$", prefix):
                    continue
            yield rule, match.start()


def main():
    exceptions = Counter()
    for line in Path("Scripts/product-lints-allowlist.txt").read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        rule, path, statement, reason = line.split("\t")
        if not reason.strip():
            raise SystemExit(f"Missing reason for {rule} exception in {path}.")
        exceptions[rule, path, statement] += 1

    errors = []
    for path in sorted(Path("Sources").rglob("*.swift")):
        source = path.read_text()
        reported = set()
        for rule, offset in sorted(violations(path, source), key=lambda violation: violation[1]):
            start = source.rfind("\n", 0, offset) + 1
            end = source.find("\n", offset)
            line = source[start:len(source) if end < 0 else end].strip()
            if (rule, start) in reported:
                continue
            reported.add((rule, start))
            entry = rule, str(path), line
            if exceptions[entry]:
                exceptions[entry] -= 1
                continue
            number = source.count("\n", 0, offset) + 1
            errors.append(f"{path}:{number}: {rule}: {line}")

    for (rule, path, line), count in exceptions.items():
        if count:
            errors.append(f"{path}: remove {count} unused {rule} exception(s) for {line!r}")
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    main()
