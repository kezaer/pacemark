"""Require the stress cases to be visible in the Accounts and Add Source captures."""
import json
import sys
from pathlib import Path

directory, name, width, source = sys.argv[1:]


def report(pose):
    return json.loads((Path(directory) / f"{name}-{pose}.check.json").read_text())


def check_sheet(pose, required):
    capture = report(pose)
    fitted = {(item["text"], item["cell"]) for item in capture["accountsText"] if item["inSheet"] and item["fits"]}
    failures = [f"{name} {pose}: {text!r} did not fit in {cell}" for text, cell in sorted(required - fitted)]
    if abs(capture["geometry"][0]["w"] - int(width)) > 1:
        failures.append(f"{name} {pose}: unexpected settings window width")
    return failures


if source == "claude":
    failures = check_sheet("add-source", {
        ("Add a Claude source", "sheetTitle"), ("Existing CLI", "sheetChoice"),
        ("Separate login", "sheetChoice"), ("Cancel", "sheetFooter"),
    }) + check_sheet("existing-cli", {
        ("Existing CLI · Claude", "sheetTitle"), ("Default CLI", "sheetChoice"),
        ("Back", "sheetFooter"), ("Done", "sheetFooter"),
    })
    if failures:
        sys.exit("\n".join(failures))
    sys.exit(0)


accounts = [report(pose) for pose in ("top", "0.33", "0.66", "bottom")]
sheet = report("add-source")
visible_accounts = {
    item["text"] for capture in accounts for item in capture["accountsText"] if not item["inSheet"]
}
visible_sheet = {item["text"] for item in sheet["accountsText"] if item["inSheet"]}
required_sheet = {"Local (T3 Code)", "Shared Infrastructure and Quality (T3 Code)", "Signed out", "Sign In", "Add"}
required_accounts = required_sheet | {
    "Account", "Source and plan", "Last read", "Account actions", "Folder", "T3 Code", "Separate",
    "Fixture Owned", "International Research and Development", "100 (T3 Code)", "200 (T3 Code)",
    "Off in T3", "first@example.com", "second@example.com", "~/.codex-local",
    "international.research.and.development@workspace.accounts.example.com",
    "~/Library/Application Support/Shared Infrastructure/International Research and Development/Codex",
    "T3 Code + CLI" if source == "t3" else "Separate + CLI",
    "Checking usage…", "Waiting for sign-in…", "Stale", "Sign in to Codex for this folder",
    "Another Codex sign-in is open", "Removing…", "Close setup, then try again", "Couldn’t remove",
    "Terminal didn’t open, and the recovery command couldn’t be copied. Try again.",
    "Not tracked", "Continue Setup", "Show Terminal",
    "Opening Terminal…", "Waiting for device code…", "Waiting for approval…", "Waiting for Claude Code…",
    "Checking sign-in…", "Confirming sign-in…", "Checking approval…", "Confirming approval…",
    "Checking Claude Code…", "Confirming…", "Last reading",
    "Sign in with a ChatGPT subscription to see Codex usage",
}
failures = []
for text, cell in (
    ("Needs action", "lastRead"),
    ("SuperGrok Enterprise Research Preview", "source"),
    ("0.37.123-rc.20261203 (Grok Build CLI)", "source"),
):
    if not any(
        item["text"] == text and item["cell"] == cell and item["fits"] and not item["inSheet"]
        for capture in accounts for item in capture["accountsText"]
    ):
        failures.append(f"{name} Accounts: {text!r} did not fit in a visible {cell} cell")
for surface, required, visible in (
    ("Accounts", required_accounts, visible_accounts),
    ("Add Source", required_sheet, visible_sheet),
):
    if missing := required - visible:
        failures.append(f"{name} {surface} missing visible measurements: {', '.join(sorted(missing))}")
if any(abs(capture["geometry"][0]["w"] - int(width)) > 1 for capture in (*accounts, sheet)):
    failures.append(f"{name} settings window width differs from the requested width")
if failures:
    sys.exit("\n".join(failures))
