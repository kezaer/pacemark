#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - "$@" <<'PY'
from pathlib import Path
import re
import sys

credential_path = re.compile(
    r'\b(?:auth|credentials?|oauth[-_]?tokens?|tokens?|secrets?)\.(?:json|toml|plist|txt)\b'
    r'|\.claude\.json\b|\bantigravity-oauth-token\b'
    r'|\b(?:auth|credential|token)(?:File|Path|URL)\b',
    re.IGNORECASE,
)
file_read = re.compile(
    r'\b(?:contentsOf(?:File)?|contents\s*\(\s*atPath|forReading(?:From|AtPath)'
    r'|contentsAtPath|InputStream\s*\(\s*url|fopen|open|readlink)\s*[:(]'
)
banned = {
    "provider backend URL": re.compile(
        r'chatgpt\.com\s*/\s*backend-api\b|cli-chat-proxy\.grok\.com\b', re.IGNORECASE
    ),
    "Keychain secret access": re.compile(
        r'\b(?:SecItemCopyMatching|SecItemAdd|SecItemUpdate|SecKeychainFindGenericPassword'
        r'|find-generic-password|kSecReturnData)\b'
    ),
    "bearer authorization": re.compile(r'\bauthorization\s*:\s*bearer\b|["\']bearer\s', re.IGNORECASE),
}


def check(source):
    # Ignore whole-line comments and preserve line numbers for actionable errors.
    code = "\n".join("" if line.lstrip().startswith("//") else line for line in source.splitlines())
    for reason, pattern in banned.items():
        for match in pattern.finditer(code):
            yield code.count("\n", 0, match.start()) + 1, reason
    # Keep credential-path checks in metadata-only files. A content reader in
    # the same file fails even if a local variable or injected closure hides the path.
    if credential_path.search(code):
        for match in file_read.finditer(code):
            yield code.count("\n", 0, match.start()) + 1, "credential path and file content reader"


def self_test():
    cases = {
        'let file = home.appendingPathComponent("auth.json")\nfileExists(atPath: file.path)': None,
        'try FileManager.default.attributesOfItem(atPath: credentialPath)': None,
        'let capture = try Data(contentsOf: usageFixture)': None,
        '// Do not read auth.json\nlet capture = try Data(contentsOf: usageFixture)': None,
        'let file = home.appendingPathComponent("auth.json")\ntry Data(\ncontentsOf: file)': "credential path and file content reader",
        'let load = { try Data(contentsOf: $0) }\nlet file = home.appendingPathComponent(".credentials.json")': "credential path and file content reader",
        'let file = CodexCLI.authFile(in: home)\nlet data = FileManager.default.contents(atPath: file.path)': "credential path and file content reader",
        'let handle = try FileHandle(forReadingFrom: credentialURL)': "credential path and file content reader",
        'let data = try String(contentsOfFile: tokenPath)': "credential path and file content reader",
        'request.setValue("Bearer \\(token)",\n forHTTPHeaderField: "Authorization")': "bearer authorization",
        'let headers = ["Authorization":\n"Bearer \\(key)"]': "bearer authorization",
        'let endpoint = "https://chatgpt.com/backend-api/wham/usage"': "provider backend URL",
        'let endpoint = "https://cli-chat-proxy.grok.com/v1/billing"': "provider backend URL",
        'SecItemCopyMatching(query as CFDictionary, &item)': "Keychain secret access",
        'let args = ["find-generic-password", "-w"]': "Keychain secret access",
    }
    for source, expected in cases.items():
        found = [reason for _, reason in check(source)]
        assert found == ([] if expected is None else [expected]), (source, found)


if sys.argv[1:] == ["--self-test"]:
    self_test()
    sys.exit()
if sys.argv[1:]:
    sys.exit("Usage: check-no-credential-reads.sh [--self-test]")
failures = [
    f"{path}:{line}: {reason}. Use the official client."
    for path in sorted(Path("Sources").rglob("*.swift"))
    for line, reason in check(path.read_text())
]
if failures:
    sys.exit("\n".join(failures))
PY
