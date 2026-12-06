#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
python3 - <<'PY'
import sys
from pathlib import Path
import re

sys.path.insert(0, "Scripts")
from swift_copy import check_scanner, display_punctuation_offsets, em_dash_offsets

check_scanner()

# P9 Alert delivery stays inside the app, including in the hosted tests.
for root in ('Sources', 'Tests', 'Pacemark.xcodeproj'):
    for path in Path(root).rglob('*'):
        if path.suffix not in ('.swift', '.pbxproj', '.entitlements'):
            continue
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if re.search(r'UNUserNotificationCenter|requestAuthorization|UserNotifications', line):
                raise SystemExit(f'{path}:{number}: use Pacemark callouts for alerts')

tokens = re.compile(r'//[^\n]*|/\*.*?\*/|"""(.*?)"""|"((?:\\.|[^"\\\n])*)"', re.S)
popover_shell_files = {'PopoverView.swift', 'LedgerChrome.swift'}
live_count_copy = re.compile(r'(?:Pacemark, )?(?:\\\([^)]*\)|\d+) live')
out_of_scope_copy = re.compile(r'\b(?:widgets?|mobile|iPhone|iPad)\b', re.I)
shell_command_files = {'ClaudeSetupCommand.swift', 'CLIExecutableResolver.swift', 'CursorConnection.swift', 'GrokConnection.swift', 'SetupCompletionCommand.swift'}
# Developer diagnostics are outside the app and setup handoffs.
diagnostic_files = {'UIBenchHarness.swift', 'PaceReplay.swift'}
diagnostic_prints = (
    'print("bundle id:', 'print("RESULT: login required', 'print("key source: file', 'print("RESULT: stale',
)
core_copy_folders = {"Models", "Notifications"}
for target in ('PacemarkApp', 'PacemarkCore', 'PacemarkSharedUI'):
    for path in (Path('Sources') / target).rglob('*.swift'):
        source = path.read_text()
        # Placeholder strings can live in provider extensions outside the UI directory.
        for match in re.finditer(r'"(?:sk-|xai-|Add [Ss]ource)[^"\n]*\.\.\.[^"\n]*"', source):
            number = source.count('\n', 0, match.start()) + 1
            raise SystemExit(f'{path}:{number}: use an ellipsis in the placeholder or action label')
        if path.name not in diagnostic_files:
            for offset in em_dash_offsets(source):
                line_start = source.rfind('\n', 0, offset) + 1
                if path.name == 'PacemarkApp.swift' and source[line_start:].lstrip().startswith(diagnostic_prints):
                    continue
                number = source.count('\n', 0, offset) + 1
                raise SystemExit(f'{path}:{number}: use sentence punctuation or leave an empty cell blank')
        if (target == 'PacemarkSharedUI' or 'UI' in path.parts or path.name in {'AboutLinks.swift', 'PacemarkImportNotice.swift'}
                or (target == 'PacemarkCore' and path.parts[2] in core_copy_folders)):
            for offset in display_punctuation_offsets(source):
                number = source.count('\n', 0, offset) + 1
                raise SystemExit(f'{path}:{number}: use a curly apostrophe or ellipsis in display copy')
        for match in tokens.finditer(source):
            literal = match.group(1) or match.group(2)
            if literal and '&' in literal and path.name not in shell_command_files:
                number = source.count('\n', 0, match.start()) + 1
                raise SystemExit(f'{path}:{number}: use "and" in display copy')
            if literal and 'UI' in path.parts and out_of_scope_copy.search(literal):
                number = source.count('\n', 0, match.start()) + 1
                raise SystemExit(f'{path}:{number}: omit widget and mobile references')
            if literal and path.name in popover_shell_files and (
                literal == 'Pacemark' or live_count_copy.fullmatch(literal)
            ):
                number = source.count('\n', 0, match.start()) + 1
                raise SystemExit(f'{path}:{number}: omit the standalone popover title and live count')
import subprocess

# P16 Visible copy uses Pacemark. Attribution and legacy storage identifiers may use the old name.
credit = "Pacemark by Nikolai Fateev is a GPL-3.0 modified version of Headroom by Kyle Zantos."
legacy_services = ("Headroom OpenAI Admin API Key", "Headroom Anthropic Admin API Key", "Headroom xAI Management API Key")
legacy_paths = ("Headroom/Accounts", "Headroom/expiring-resets.v1.json")
allowed = {
    "BEHAVIOR.md": ("`Headroom`", *legacy_paths, *legacy_services),
    "Tests/Fixtures/stored-state.json": ('"key": "Headroom"', *legacy_paths, *legacy_services),
    "PRODUCT.md": ("No Headroom names in anything a user can see, and no widget or mobile references.",),
    "Sources/PacemarkApp/PacemarkImportNotice.swift": ('"com.kylezantos.headroom"',),
    "Sources/PacemarkApp/UI/Settings/AboutPane.swift": ('"Based on Headroom by Kyle Zantos."',),
    "project.yml": ('"Copyright © 2026 Nikolai Fateev. Based on Headroom by Kyle Zantos. GPL-3.0."',),
    "Pacemark.xcodeproj/project.pbxproj": ('"Copyright © 2026 Nikolai Fateev. Based on Headroom by Kyle Zantos. GPL-3.0."',),
    "Sources/PacemarkCore/Providers/AccountStorage.swift": ('static let sharedSupportFolder = "Headroom"',),
    "Sources/PacemarkCore/Models/AccountIdentity.swift": ('"headroom.identity.v',),
    "Sources/PacemarkCore/Credentials/CredentialModels.swift": tuple(f'"{service}"' for service in legacy_services),
    "Sources/PacemarkCore/Engine/PacemarkImport.swift": ('"co.zantos.headroom.bench."',),
    "Tests/PacemarkCoreTests/PacemarkImportTests.swift": ('"co.zantos.headroom.bench."',),
    "Scripts/clean-test-preferences.sh": ('"com.kylezantos.headroom.plist"',),
    "Scripts/test-clean-test-preferences.sh": ('com.kylezantos.headroom.plist',),
}
historical = ("BUGS.md", "docs/solutions/")
result = subprocess.run(["git", "grep", "-inE", "headroom|zantos"], capture_output=True, text=True)
if result.returncode not in (0, 1):
    raise SystemExit(result.stderr)
for record in result.stdout.splitlines():
    path, number, line = record.split(":", 2)
    if path in ("LICENSE", "NOTICE", "Scripts/check-pacemark-copy.sh") or path.startswith(historical):
        continue
    if path == "README.md" and line.startswith(credit) and not re.search(r"headroom|zantos", line[len(credit):], re.I):
        continue
    if path == "Scripts/clean-test-preferences.sh" and re.fullmatch(r"(?:co\.zantos\.headroom\.|headroom\.|HeadroomT3)[\w.-]+", line):
        continue
    for literal in allowed.get(path, ()):
        line = line.replace(literal, "")
    if re.search(r"headroom|zantos", line, re.I):
        raise SystemExit(f"{path}:{number}: unexpected legacy reference")
PY
