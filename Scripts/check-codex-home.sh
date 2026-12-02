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
    r'"(?:[^"]*/)?auth\.json"|"(?:[^"]*/)?\.codex(?:/[^"]*)?"'
    r'|"CODEX_HOME"|\b(?:CODEX_HOME=|(?:unset|env -u) CODEX_HOME\b)'
    r'|\bCodexCLI\.authFile\b'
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
    for number, line in enumerate(path.read_text().splitlines(), start=1):
        code = line.strip()
        if not code.startswith("//") and path_or_override.search(code) and (str(path), code) not in allowed:
            unexpected.append(f"{path}:{number}: resolve Codex home and auth paths through CodexCLI")
if unexpected:
    sys.exit("\n".join(unexpected))
PY
