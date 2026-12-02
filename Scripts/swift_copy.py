"""Find copy punctuation in Swift strings, including strings inside interpolation."""

import re


RAW_OPENER = re.compile(r'(#+)(?="|/)')
BARE_REGEX = re.compile(r'/(?:\\[^\n]|[^/\\\n])+/')
BLOCK_COMMENT_TOKEN = re.compile(r'/\*|\*/')
UNICODE_DASH = re.compile(r'u\{0*2014\}')
EM_DASH = re.compile('—')
DISPLAY_PUNCTUATION = re.compile(r"(?<=\w)'(?=\w|\s|[.,!?]|$)|\.\.\.")


def em_dash_offsets(source):
    return punctuation_offsets(source, EM_DASH, UNICODE_DASH)


def display_punctuation_offsets(source):
    return punctuation_offsets(source, DISPLAY_PUNCTUATION)


def punctuation_offsets(source, punctuation, unicode_escape=None):
    offsets = []

    def skip_block_comment(index):
        depth = 1
        for token in BLOCK_COMMENT_TOKEN.finditer(source, index):
            depth += 1 if token[0] == '/*' else -1
            if depth == 0:
                return token.end()
        return len(source)

    def scan_string(index, hashes):
        quote = '"""' if source.startswith('"""', index) else '"'
        end = quote + hashes
        escape = '\\' + hashes
        index += len(quote)
        while index < len(source):
            if source.startswith(end, index):
                return index + len(end)
            if source.startswith(escape, index):
                escaped = index + len(escape)
                if source.startswith('(', escaped):
                    index = scan_code(escaped + 1, interpolation=True)
                    continue
                if unicode_escape and unicode_escape.match(source, escaped):
                    offsets.append(index)
                # A recognized escape consumes the next character, including a quote.
                if not hashes or source[escaped:escaped + 1] in ('"', '\\', '0', 'n', 'r', 't', 'u', '\n'):
                    index = escaped + 1
                    continue
            if punctuation.match(source, index):
                offsets.append(index)
            index += 1
        return index

    def scan_code(index, interpolation=False):
        depth = int(interpolation)
        while index < len(source):
            char = source[index]
            if source.startswith('//', index):
                newline = source.find('\n', index + 2)
                index = len(source) if newline < 0 else newline + 1
                continue
            if source.startswith('/*', index):
                index = skip_block_comment(index + 2)
                continue
            raw = RAW_OPENER.match(source, index) if char == '#' else None
            if raw:
                hashes, index = raw[1], raw.end()
                if source[index] == '/':
                    tokens = re.compile(r'\\[\s\S]|/' + hashes)
                    end = next((match.end() for match in tokens.finditer(source, index + 1) if match[0][0] == '/'), None)
                    index = end if end is not None else len(source)
                    continue
                char = '"'
            if char == '"':
                index = scan_string(index, raw[1] if raw else '')
                continue
            if char == '/' and (index == 0 or source[index - 1].isspace() or source[index - 1] in '([{=:,;!?'):
                # Bare regex delimiters hug the pattern. A spaced division operator
                # or a slash attached to its left operand stays in Swift code.
                regex = BARE_REGEX.match(source, index)
                if regex and not (source[index + 1].isspace() or source[regex.end() - 2].isspace()):
                    index = regex.end()
                    continue
            if interpolation:
                if char == '(':
                    depth += 1
                elif char == ')':
                    depth -= 1
                    if depth == 0:
                        return index + 1
            index += 1
        return index

    scan_code(0)
    return offsets


def check_scanner():
    cases = [
        ('let raw = #"a " b"# // note — "x"', []),
        ('/* outer /* inner */ "—" */ let visible = "Good"', []),
        (r'let pattern = /["—]|\/\//; let ratio = 8/2/4; let visible = "A—B"', ['—']),
        ('let pattern = ##/\n["—] // still regex\n/##; let visible = #"A—B"#', ['—']),
        (r'let pattern = #/before\/#after "—"/#; let visible = "A—B"', ['—']),
        ('let raw = ##"a " b —"##', ['—']),
        (r'let literal = "text \\u{2014}"; let visible = "\u{02014}"', [r'\u{02014}']),
        (r'let literal = #"\u{2014}"#; let visible = #"\#u{2014}"#', [r'\#u{2014}']),
        ('let visible = """\nA — B\n"""', ['—']),
        ('let visible = "value: \\(label(/* — */ fallback: "A—B"))"', ['—']),
        ('let visible = #"value: \\#(label(/* — */ fallback: "A—B"))"#', ['—']),
    ]
    for source, expected in cases:
        actual = em_dash_offsets(source)
        # Assert positions as well as counts, so a false positive cannot mask a missed dash.
        wanted = [source.rindex(dash) for dash in expected]
        if actual != wanted:
            raise AssertionError(f'{source!r}: expected offsets {wanted}, got {actual}')
    for source, expected in [
        ('let text = "Don’t worry…"; let range = 1...3 // Don\'t...', []),
        ('let text = "Users\' settings"; let message = "Don\'t wait..."', ["'", "'", "..."]),
        (r'''let raw = #"Couldn’t read \#(fallback("can't load..."))"#''', ["'", "..."]),
        ('let raw = #"Loading..."# /* "Don\'t" */; let regex = #/[\'...]/#', ["..."]),
    ]:
        actual = [source[offset:offset + (3 if source[offset] == '.' else 1)]
                  for offset in display_punctuation_offsets(source)]
        if actual != expected:
            raise AssertionError(f'{source!r}: expected {expected}, got {actual}')
