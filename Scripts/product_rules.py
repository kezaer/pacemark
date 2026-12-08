"""Check that product rules are covered and default changes receive a brief update."""

import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path


def git(*args, stderr=None):
    return subprocess.check_output(["git", *args], stderr=stderr)


def check_coverage():
    rules = re.findall(r"^- \*\*(P[1-9][0-9]*)\s", Path("PRODUCT.md").read_text(), re.M)
    if not rules or len(set(rules)) != len(rules):
        raise SystemExit("PRODUCT.md must declare unique product rule IDs.")

    test_name = re.compile(r"^\s*@Test\b[\s\S]*?\bfunc\s+(\w+)\s*\(", re.M)
    id_in_name = re.compile(r"(?:^|_|[a-z])(P[1-9][0-9]*)(?=$|_|[A-Z])")
    test_comment = re.compile(r"^\s*//\s+(P[1-9][0-9]*)(?=\s|:|$)", re.M)
    covered = set()
    for source in Path("Tests").rglob("*.swift"):
        content = source.read_text()
        names = test_name.findall(content)
        if names:
            covered.update(test_comment.findall(content))
            covered.update(rule for name in names for rule in id_in_name.findall(name))

    for rule, script in {
        "P16": Path("Scripts/check-pacemark-copy.sh"),
        "P18": Path(".github/workflows/ci.yml"),
    }.items():
        if re.search(rf"^\s*#\s+{rule}(?=\s|:|$)", script.read_text(), re.M):
            covered.add(rule)

    missing = [rule for rule in rules if rule not in covered]
    if missing:
        raise SystemExit(f"Missing product rule coverage: {', '.join(missing)}")


def resolve_base(base_ref):
    # A push after a force-push or a new branch can name a commit that no longer exists.
    for ref in (base_ref, "origin/main"):
        try:
            return git("merge-base", "HEAD", ref, stderr=subprocess.DEVNULL).decode().strip()
        except subprocess.CalledProcessError:
            continue
    raise SystemExit(f"Can't find a merge base for {base_ref} or origin/main.")


def check_defaults(base_ref):
    base = resolve_base(base_ref)
    defaults = Path("Tests/Fixtures/product-defaults.json")
    if not defaults.is_file():
        raise SystemExit(f"Missing {defaults}.")
    changed = set(git("diff", "--name-only", "-z", base, "--", "PRODUCT.md", str(defaults)).split(b"\0"))
    untracked = set(git("ls-files", "--others", "--exclude-standard", "-z", "--", str(defaults)).split(b"\0"))
    if str(defaults).encode() in changed | untracked and b"PRODUCT.md" not in changed:
        raise SystemExit(f"Update PRODUCT.md in the same diff as {defaults}.")


def check_packaged_defaults(bundle):
    with (Path(bundle) / "Contents/Info.plist").open("rb") as plist:
        info = plistlib.load(plist)
    expected = json.loads(Path("Tests/Fixtures/product-defaults.json").read_text())["packaged"]
    if "PacemarkBuildDescription" in info:
        expected["SUEnableAutomaticChecks"] = False
        expected["SUAllowsAutomaticUpdates"] = False
    actual = {key: info.get(key) for key in expected}
    if any(type(actual[key]) is not type(value) or actual[key] != value
           for key, value in expected.items()):
        raise SystemExit(f"Packaged defaults differ. Expected {expected}, got {actual}.")


if __name__ == "__main__":
    if sys.argv[1] == "--packaged-defaults":
        check_packaged_defaults(sys.argv[2])
    else:
        check_coverage()
        check_defaults(sys.argv[1])
