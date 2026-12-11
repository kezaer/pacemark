#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - "$@" <<'PY'
from collections import Counter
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
    r'|read\s*\(\s*upToCount|contentsAtPath|InputStream\s*\(\s*url|fopen|open|readlink)\s*[:(]'
)
banned = {
    "provider backend URL": re.compile(
        r'chatgpt\.com\s*/\s*backend-api\b|cli-chat-proxy\.grok\.com\b', re.IGNORECASE
    ),
    "sign-in token field": re.compile(r'\b(?:access[_-]?token|id[_-]?token|refresh[_-]token)\b', re.IGNORECASE),
    "Keychain access": re.compile(
        r'\b(?:SecItemCopyMatching|SecItemAdd|SecItemUpdate|SecItemDelete|SecKeychainFindGenericPassword'
        r'|find-generic-password|kSecReturnData|kSecReturnAttributes|kSecAttrService|kSecAttrAccount)\b'
    ),
    "Grok sign-in scope": re.compile(r'https://auth\.x\.ai::'),
    "reporting host": re.compile(r'\b(?:api\.openai\.com|api\.anthropic\.com|management-api\.x\.ai)\b', re.IGNORECASE),
    "authorization header": re.compile(r'\bauthorization\s*:\s*bearer\b|["\']bearer\s|["\']x-api-key["\']', re.IGNORECASE),
}

store = "Sources/PacemarkCore/Credentials/CredentialStore.swift"
spend = "Sources/PacemarkCore/Providers/APISpendProviders.swift"
claude = "Sources/PacemarkCore/Providers/ClaudeAccountEmailReader.swift"
grok = "Sources/PacemarkCore/Providers/GrokHTTPUsageSource.swift"
grok_host = 'private static let endpoint = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!'
grok_header = r'"Authorization": "Bearer \(credential.bearer)",'
grok_open = "let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)"
grok_read = "data = try handle.read(upToCount: maximumBytes + 1)"
grok_scope = 'scope.hasPrefix("https://auth.x.ai::")'

# Permit exact lines and their current occurrence counts. Every other access in
# these files is still checked. The app's reporting Keychain selectors are fixed
# by APIKeyProvider; no provider client's Keychain items are queried.
allowed = {
    store: {
        "Keychain access": [
            "query[kSecReturnAttributes as String] = true",
            "let status = SecItemCopyMatching(query as CFDictionary, &attributes)",
            "query[kSecReturnData as String] = true",
            "let status = SecItemCopyMatching(query as CFDictionary, &item)",
            "let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)",
            "let addStatus = SecItemAdd(add as CFDictionary, nil)",
            "let status = SecItemDelete(query as CFDictionary)",
            "kSecAttrService as String: provider.keychainService,",
            "kSecAttrAccount as String: provider.rawValue,",
        ],
    },
    # User-entered reporting keys go to these official reporting endpoints.
    spend: {
        "reporting host": [
            'static let endpoint = URL(string: "https://api.openai.com/v1/organization/costs")!',
            'static let endpoint = URL(string: "https://api.anthropic.com/v1/organizations/cost_report")!',
            'static let validationEndpoint = URL(string: "https://management-api.x.ai/auth/management-keys/validation")!',
            'static let billingTeamsEndpoint = URL(string: "https://management-api.x.ai/v1/billing/teams")!',
        ],
        "authorization header": [
            r'return await fetchCosts(range: range, headers: ["Authorization": "Bearer \(key)"])',
            '"x-api-key": key,',
            r'let headers = ["Authorization": "Bearer \(key)"]',
        ],
    },
    # Legacy Grok billing uses exactly one account-local reader, one fixed
    # endpoint, and one bearer header. No allowance for another credential path.
    grok: {
        "provider backend URL": [grok_host],
        "authorization header": [grok_header],
        "Grok sign-in scope": [grok_scope + " ? entry as? [String: Any] : nil"],
        "Grok CLI billing credential reader": [grok_open, grok_read],
    },
    # The reader projects only oauthAccount's three identity fields. This
    # exception does not apply if the file refers to any other credential path.
    claude: {
        "Claude account metadata reader": ["return try Data(contentsOf: metadata)"],
    },
    # The registrar validates the Claude config path and opens it without following a final symlink.
    # It decodes only mcpServers.pacemark.
    "Sources/PacemarkCore/AgentAccess/AgentAppRegistrar.swift": {
        "Claude account metadata reader": [
            "let descriptor = open(resolved.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)",
        ],
    },
}


def check(source, path=""):
    lines = source.splitlines()
    code = "\n".join("" if line.lstrip().startswith("//") else line for line in lines)
    rules = dict(banned)
    paths = {match.group().lower() for match in credential_path.finditer(code)}
    if paths:
        reason = "credential path and file content reader"
        if paths == {".claude.json"}:
            reason = "Claude account metadata reader"
        elif path == grok and paths == {"auth.json"}:
            reason = "Grok CLI billing credential reader"
        rules[reason] = file_read

    for reason, pattern in rules.items():
        remaining = Counter(allowed.get(path, {}).get(reason, []))
        for match in pattern.finditer(code):
            line = code.count("\n", 0, match.start())
            statement = lines[line].strip()
            if remaining[statement]:
                remaining[statement] -= 1
            else:
                yield line + 1, reason


def self_test():
    cases = [
        ("", 'let file = home.appendingPathComponent("auth.json")\nfileExists(atPath: file.path)', []),
        ("", 'try FileManager.default.attributesOfItem(atPath: credentialPath)', []),
        ("", '// Do not read auth.json\nlet capture = try Data(contentsOf: usageFixture)', []),
        ("", 'let file = home.appendingPathComponent("auth.json")\ntry Data(\ncontentsOf: file)', ["credential path and file content reader"]),
        ("", 'let load = { try Data(contentsOf: $0) }\nlet file = home.appendingPathComponent(".credentials.json")', ["credential path and file content reader"]),
        ("", 'let file = CodexCLI.authFile(in: home)\nlet data = FileManager.default.contents(atPath: file.path)', ["credential path and file content reader"]),
        ("", 'let handle = try FileHandle(forReadingFrom: credentialURL)', ["credential path and file content reader"]),
        ("", 'let data = try String(contentsOfFile: tokenPath)', ["credential path and file content reader"]),
        (claude, 'let name = ".claude.json"\nreturn try Data(contentsOf: metadata)', []),
        (claude, 'let name = ".claude.json"\nlet auth = "auth.json"\nreturn try Data(contentsOf: metadata)', ["credential path and file content reader"]),
        ("", 'let name = ".claude.json"\nreturn try Data(contentsOf: metadata)', ["Claude account metadata reader"]),
        (claude, 'let name = ".claude.json"\nreturn try Data(contentsOf: metadata)\nreturn try Data(contentsOf: metadata)', ["Claude account metadata reader"]),
        ("", r'request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")', ["authorization header"]),
        (spend, r'let headers = ["Authorization": "Bearer \(key)"]', []),
        (spend, r'let headers = ["Authorization": "Bearer \(session.accessToken)"]', ["sign-in token field", "authorization header"]),
        (spend, 'static let endpoint = URL(string: "https://api.openai.com/v1/organization/costs")!', []),
        (spend, 'static let endpoint = URL(string: "https://api.openai.com/v1/other")!', ["reporting host"]),
        (spend, 'let endpoint = "https://chatgpt.com/backend-api/wham/usage"', ["provider backend URL"]),
        (spend, 'let endpoint = "https://cli-chat-proxy.grok.com/v1/billing"', ["provider backend URL"]),
        (grok, '\n'.join(['let file = home.appendingPathComponent("auth.json")', grok_open, grok_read, grok_host, grok_header]), []),
        ("", '\n'.join(['let file = home.appendingPathComponent("auth.json")', grok_open]), ["credential path and file content reader"]),
        (grok, '\n'.join(['let file = home.appendingPathComponent("auth.json")', grok_open, grok_read, grok_read]), ["Grok CLI billing credential reader"]),
        (grok, '\n'.join(['let file = "auth.json"', 'let other = "token.json"', grok_open]), ["credential path and file content reader"]),
        (grok, grok_host.replace("billing?format=credits", "other"), ["provider backend URL"]),
        (grok, grok_header.replace("credential.bearer", "other"), ["authorization header"]),
        (grok, 'let environment = "https://auth.x.ai::other"', ["Grok sign-in scope"]),
        (store, 'let status = SecItemCopyMatching(query as CFDictionary, &attributes)', []),
        (store, 'query[kSecReturnData as String] = true', []),
        (store, 'anotherQuery[kSecReturnData as String] = true', ["Keychain access"]),
        (store, 'kSecAttrService as String: "Claude Code-credentials",', ["Keychain access"]),
        (claude, 'let status = SecItemCopyMatching(query as CFDictionary, &item)', ["Keychain access"]),
        ("", 'let args = ["find-generic-password", "-w"]', ["Keychain access"]),
        ("", 'let jsonField = "refresh_token"', ["sign-in token field"]),
        ("", 'let accountReadParameters = ["refreshToken": false]', []),
    ]
    for path, source, expected in cases:
        found = [reason for _, reason in check(source, path)]
        assert found == expected, (path, source, found)

    # Check that each exception actually applies at its production location.
    for path in allowed:
        assert not list(check(Path(path).read_text(), path)), path


if sys.argv[1:] == ["--self-test"]:
    self_test()
    sys.exit()
if sys.argv[1:]:
    sys.exit("Usage: check-no-credential-reads.sh [--self-test]")
failures = [
    f"{path}:{line}: {reason}. Use the official client."
    for path in sorted(Path("Sources").rglob("*.swift"))
    for line, reason in check(path.read_text(), str(path))
]
if failures:
    sys.exit("\n".join(failures))
PY
