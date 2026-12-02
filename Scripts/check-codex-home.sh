#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Grok has its own auth.json. The Accounts fallback is a display label for demos
# without a resolved home. All Codex filesystem paths and CLI overrides go through CodexCLI.
python3 - <<'PY'
from pathlib import Path
import re
import sys

path_or_override = re.compile(
    r'"(?:[^"\n]*/)?(?:auth\.json|config\.toml)"|"(?:[^"\n]*/)?\.codex(?:/[^"\n]*)?"'
    r'|"CODEX_HOME"|\b(?:CODEX_HOME=|(?:unset|env -u) CODEX_HOME\b)'
    r'|\bCodexCLI\.authFile\b|\bcodexHome:\s*nil\b'
)
allowed = {
    ("Sources/PacemarkApp/PacemarkApp.swift", 'authPath = home.appendingPathComponent("auth.json")'),
    ("Sources/PacemarkApp/UI/AccountsSettingsInteractions.swift", 'case .codex: "~/.codex"'),
    ("Sources/PacemarkCore/Providers/GrokUsageSource.swift", '.appendingPathComponent(".grok/auth.json")'),
    ("Sources/PacemarkCore/Providers/ProviderAccountConfiguration.swift",
     'grokAuthFile: userHome.appendingPathComponent(".grok/auth.json")'),
    ("Sources/PacemarkCore/Providers/ProviderAccountConfiguration.swift",
     'grokAuthFile: root.appendingPathComponent("auth.json")'),
    ("Sources/PacemarkCore/Credentials/CodexAuthReader.swift",
     'self.path = path ?? CodexCLI.authFile(in: CodexCLI.defaultHome())'),
    ("Sources/PacemarkCore/RealShapeFixture.swift", 'try Data().write(to: CodexCLI.authFile(in: directory))'),
}
unexpected = []
for path in sorted(Path("Sources").rglob("*.swift")):
    if path == Path("Sources/PacemarkCore/Providers/CodexConnection.swift"):
        continue
    lines = [line.strip() for line in path.read_text().splitlines()]
    source = "\n".join("" if line.startswith("//") else line for line in lines)
    for match in path_or_override.finditer(source):
        number = source.count("\n", 0, match.start()) + 1
        if (str(path), lines[number - 1]) not in allowed:
            unexpected.append(f"{path}:{number}: resolve Codex home and auth paths through CodexCLI")
if unexpected:
    sys.exit("\n".join(unexpected))
PY
