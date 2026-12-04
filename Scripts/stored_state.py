"""Compare Swift-declared storage and the documented inventory in both directions."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

from product_rules import git, resolve_base


INVENTORY = Path("Tests/Fixtures/stored-state.json")
BEHAVIOR = Path("BEHAVIOR.md")
KINDS = {
    "defaults": "Preferences",
    "field": "Fields in stored records",
    "support": "Files and directories",
    "support-extension": "File suffixes",
    "support-temp-prefix": "Temporary file prefixes",
    "keychain": "Keychain services",
    "platform": "Platform and update settings",
}
WRITERS = {"user", "migration", "app-derived", "provider", "default"}
FIELDS = {"kind", "key", "type", "default", "writer", "source"}


def compile_scanner(directory):
    swift = Path(subprocess.check_output(["xcrun", "--find", "swift"], text=True).strip())
    host = swift.parent.parent / "lib/swift/host"
    scanner = directory / "scan"
    subprocess.run([
        "xcrun", "swiftc", "-I", host, "-L", host, "-Xlinker", "-rpath", "-Xlinker", host,
        "Scripts/stored_state_scan.swift", "-o", scanner,
    ], check=True)
    return scanner


def collect(scanner, root=Path(".")):
    paths = sorted((root / "Sources").rglob("*.swift"))
    if not paths:
        raise ValueError("No Swift sources found.")
    output = subprocess.check_output([scanner, *paths], text=True)
    records = set()
    unresolved = []
    for line in output.splitlines():
        kind, name = line.split("\t", 1)
        if kind == "unresolved":
            unresolved.append(name.replace("\t", "  "))
        else:
            records.add((kind, name))
    if unresolved:
        raise ValueError("Unclassified persistence declarations:\n  " + "\n  ".join(unresolved))
    # App-owned settings backed by operating-system or package APIs rather than
    # a literal UserDefaults key in the Swift call.
    project = (root / "project.yml").read_text()
    static_update_configuration = {"SUFeedURL", "SUPublicEDKey"}
    sparkle_keys = (line.split(":", 1)[0].strip().removeprefix("INFOPLIST_KEY_") for line in project.splitlines()
                    if line.strip().startswith("INFOPLIST_KEY_SU"))
    records.update(("platform", key) for key in sparkle_keys if key not in static_update_configuration)
    launch = root / "Sources/PacemarkCore/Settings/LaunchAtLogin.swift"
    if launch.is_file() and "SMAppService.mainApp" in launch.read_text():
        records.add(("platform", "SMAppService.mainApp"))
    updates = root / "Sources/PacemarkApp/SoftwareUpdateController.swift"
    if updates.is_file() and "updater?.lastUpdateCheckDate" in updates.read_text():
        records.add(("platform", "Sparkle.lastUpdateCheckDate"))
    return records


def validate_inventory(rows):
    keys = set()
    for row in rows:
        if set(row) != FIELDS or any(not isinstance(value, str) or not value.strip() for value in row.values()):
            raise ValueError(f"Invalid stored-state row: {row}")
        if row["kind"] not in KINDS or row["writer"] not in WRITERS:
            raise ValueError(f"Unknown kind or writer: {row}")
        key = row["kind"], row["key"]
        if key in keys:
            raise ValueError(f"Duplicate stored-state entry: {' / '.join(key)}")
        keys.add(key)
    return keys


def differences(source, documented):
    return [
        *(f"Missing from {INVENTORY}: {kind} / {key}" for kind, key in sorted(source - documented)),
        *(f"No declaration for {kind} / {key} in {INVENTORY}" for kind, key in sorted(documented - source)),
    ]


def markdown_cell(value):
    return value.replace("|", "\\|")


def inventory_markdown(rows):
    lines = []
    for kind, title in KINDS.items():
        lines.extend([f"### {title}", "", "| Key or field | Type | Fresh default | Writer | Write action or origin |",
                      "| --- | --- | --- | --- | --- |"])
        groups = {}
        for row in rows:
            if row["kind"] == kind:
                metadata = tuple(markdown_cell(row[key]) for key in ("type", "default", "writer", "source"))
                groups.setdefault(metadata, []).append(f"`{markdown_cell(row['key'])}`")
        for metadata, keys in groups.items():
            lines.append("| " + " | ".join([", ".join(keys), *metadata]) + " |")
        lines.append("")
    return "\n".join(lines)


def changes_with_behavior(base_ref):
    base = resolve_base(base_ref)
    candidates = [str(INVENTORY), str(BEHAVIOR)]
    changed = set(git("diff", "--name-only", "-z", base, "--", *candidates).split(b"\0"))
    changed.update(git("ls-files", "--others", "--exclude-standard", "-z", "--", *candidates).split(b"\0"))
    return os.fsencode(INVENTORY) not in changed or os.fsencode(BEHAVIOR) in changed


def check(rows, scanner, base_ref):
    if not changes_with_behavior(base_ref):
        raise ValueError(f"Update {BEHAVIOR} in the same diff as {INVENTORY}.")
    problems = differences(collect(scanner), validate_inventory(rows))
    if problems:
        raise ValueError("\n".join(problems))
    table = inventory_markdown(rows)
    actual = BEHAVIOR.read_text().split("<!-- Stored inventory -->\n", 1)
    if len(actual) != 2 or actual[1] != table:
        raise ValueError(f"Update the inventory table in {BEHAVIOR} from {INVENTORY} (--table prints it).")
    print(f"Stored state matches code and {BEHAVIOR} ({len(rows)} entries).")


def self_test(rows, scanner, directory):
    # Use source mutations so a change to the parser cannot silently break detection.
    root = directory / "fixture"
    shutil.copytree("Sources", root / "Sources", ignore=shutil.ignore_patterns("Resources"))
    shutil.copyfile("project.yml", root / "project.yml")
    before = collect(scanner, root)
    probe = root / "Sources/Probe.swift"
    probe.write_text("""
struct Probe {
    @AppStorage("probe.wrapper") var flag = false
    func register(_ item: NSStatusItem) {
        item.autosaveName = "probe.meter"
    }
    func write(_ defaults: UserDefaults) {
        defaults.set(true, forKey: "probe.defaults")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let file = support.appendingPathComponent("probe.json")
        let query = [kSecAttrService as String: "probe.keychain"]
    }
}
""")
    model = root / "Sources/PacemarkCore/Models/MenuBarMeterSelection.swift"
    source = model.read_text().replace("public var label: String?",
                                       "public var label: String?\n        var newField: String?", 1)
    model.write_text(source.replace("public var window: MenuBarMeterWindow", "public var removedWindow: MenuBarMeterWindow", 1)
                           .replace("case account, window, label", "case account, removedWindow, label", 1))
    expected_additions = {
        ("defaults", "probe.wrapper"), ("defaults", "probe.defaults"),
        ("support", "probe.json"), ("keychain", "probe.keychain"),
        ("platform", "NSStatusItem Preferred Position probe.meter"),
        ("field", "MenuBarMeterSelection.Item.newField"), ("field", "MenuBarMeterSelection.Item.removedWindow"),
    }
    after = collect(scanner, root)
    assert expected_additions <= after - before, expected_additions - (after - before)
    assert before - after == {("field", "MenuBarMeterSelection.Item.window")}
    assert len(differences(after, before)) == len(expected_additions) + 1
    assert validate_inventory(rows) == before

    # Verify the PR base and missing-base fallback with actual git diffs.
    repo = directory / "git"
    repo.mkdir()
    previous = Path.cwd()
    try:
        os.chdir(repo)
        git("init", "-q")
        INVENTORY.parent.mkdir(parents=True)
        INVENTORY.write_text("base\n")
        BEHAVIOR.write_text("base\n")
        git("add", ".")
        git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
            "commit", "-qm", "base")
        base = git("rev-parse", "HEAD").decode().strip()
        git("update-ref", "refs/remotes/origin/main", base)
        INVENTORY.write_text("changed\n")
        assert not changes_with_behavior(base)
        assert not changes_with_behavior("unavailable-sha")
        BEHAVIOR.write_text("changed\n")
        assert changes_with_behavior(base)
        assert changes_with_behavior("unavailable-sha")
    finally:
        os.chdir(previous)
    print("Stored-state self-test passed (adds, removals and documentation diff).")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", nargs="?", default="origin/main")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--table", action="store_true")
    args = parser.parse_args()
    rows = json.loads(INVENTORY.read_text())
    if args.table:
        print(inventory_markdown(rows), end="")
        return
    with TemporaryDirectory(prefix="pacemark-stored-state-") as temporary:
        directory = Path(temporary)
        scanner = compile_scanner(directory)
        if args.self_test:
            self_test(rows, scanner, directory)
        else:
            check(rows, scanner, args.base)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
