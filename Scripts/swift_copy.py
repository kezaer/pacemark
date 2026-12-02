"""Swift source ranges used by the copy and design-system checks."""

from dataclasses import dataclass
import re


RAW_OPENER = re.compile(r'(#+)(?="|/)')
BARE_REGEX = re.compile(r'/(?:\\[^\n]|[^/\\\n])+/')
BLOCK_COMMENT_TOKEN = re.compile(r'/\*|\*/')
UNICODE_DASH = re.compile(r'u\{0*2014\}')
SINGLE_QUOTED = re.compile(r"(?<![\w'])'[^'\n]+'(?![\w'])")
DISPLAY_PUNCTUATION = re.compile(r"(?<=\w)'|\.\.\.")


@dataclass(frozen=True)
class Lexeme:
    start: int
    end: int
    # String text ranges exclude delimiters and interpolation expressions.
    parts: tuple = ()
    escape: str = ''
    interpolated: bool = False


def swift_lexemes(source, *, nested=False):
    """Return outer literals and comments, with optional literals inside interpolation."""
    lexemes = []

    def skip_block_comment(index):
        depth = 1
        for token in BLOCK_COMMENT_TOKEN.finditer(source, index):
            depth += 1 if token[0] == '/*' else -1
            if depth == 0:
                return token.end()
        return len(source)

    def scan_string(start, quote_index, hashes):
        quote = '"""' if source.startswith('"""', quote_index) else '"'
        closing = quote + hashes
        escape = '\\' + hashes
        index = part_start = quote_index + len(quote)
        parts = []
        while index < len(source) and not source.startswith(closing, index):
            if source.startswith(escape, index):
                escaped = index + len(escape)
                if source.startswith('(', escaped):
                    parts.append((part_start, index))
                    index = part_start = scan_code(escaped + 1, interpolation=True)
                    continue
                if not hashes or source[escaped:escaped + 1] in ('"', "'", '\\', '0', 'n', 'r', 't', 'u', '\n'):
                    index = escaped + 1
                    continue
            index += 1
        interpolated = bool(parts)
        parts.append((part_start, index))
        end = min(index + len(closing), len(source))
        return Lexeme(start, end, tuple(parts), escape, interpolated)

    def scan_code(index, interpolation=False):
        depth = int(interpolation)
        while index < len(source):
            char = source[index]
            raw = RAW_OPENER.match(source, index) if char == '#' else None
            if source.startswith('//', index):
                newline = source.find('\n', index + 2)
                token = Lexeme(index, len(source) if newline < 0 else newline)
            elif source.startswith('/*', index):
                token = Lexeme(index, skip_block_comment(index + 2))
            elif raw and source[raw.end()] == '/':
                terminator = re.compile(r'\\[\s\S]|/' + raw[1])
                end = next((match.end() for match in terminator.finditer(source, raw.end() + 1)
                            if match[0][0] == '/'), len(source))
                token = Lexeme(index, end)
            elif raw or char == '"':
                token = scan_string(index, raw.end() if raw else index, raw[1] if raw else '')
            elif char == '/' and (index == 0 or source[index - 1].isspace() or source[index - 1] in '([{=:,;!?'):
                # Bare regex delimiters hug the pattern. A spaced slash stays in Swift code.
                regex = BARE_REGEX.match(source, index)
                if not regex or source[index + 1].isspace() or source[regex.end() - 2].isspace():
                    index += 1
                    continue
                token = Lexeme(index, regex.end())
            else:
                if interpolation:
                    depth += (char == '(') - (char == ')')
                    if depth == 0:
                        return index + 1
                index += 1
                continue
            if nested or not interpolation:
                lexemes.append(token)
            index = token.end
        return index

    scan_code(0)
    return sorted(lexemes, key=lambda token: token.start)


def em_dash_offsets(source):
    offsets = []
    for literal in swift_lexemes(source, nested=True):
        for start, end in literal.parts:
            index = start
            while index < end:
                if source.startswith(literal.escape, index):
                    escaped = index + len(literal.escape)
                    if UNICODE_DASH.match(source, escaped):
                        offsets.append(index)
                    index = escaped
                    if index < end and source[index] != '—':
                        index += 1
                        continue
                if index < end and source[index] == '—':
                    offsets.append(index)
                index += 1
    return sorted(offsets)


def display_punctuation_offsets(source):
    offsets = []
    for literal in swift_lexemes(source, nested=True):
        if not literal.parts:
            continue
        escaped_quote = re.compile(re.escape(literal.escape) + r"([\\'])")
        positions = []
        text = []
        for start, end in literal.parts:
            part = source[start:end]
            if text:
                # Keep quoted technical text together across an interpolation without
                # treating its expression as part of the surrounding copy.
                text.append("\ufffc")
                positions.append(None)
            index = 0
            while index < len(part):
                match = escaped_quote.match(part, index)
                positions.append(start + (match.end() - 1 if match else index))
                text.append(match[1] if match else part[index])
                index = match.end() if match else index + 1
        rendered = ''.join(text)
        quotation_marks = {position for match in SINGLE_QUOTED.finditer(rendered)
                           for position in (match.start(), match.end() - 1)}
        offsets.extend(positions[match.start()] for match in DISPLAY_PUNCTUATION.finditer(rendered)
                       if match.start() not in quotation_marks)
    return sorted(offsets)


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
        ("Text(\"Choose the users'\")", ["'"]),
        (r"""Text("Can\'t read the folder")""", ["'"]),
        (r"""Text("Run 'codex login' or 'codex \(version) --help'")""", []),
        (r"""Text("Run \'codex login\'")""", []),
        ("Text(\"Run 'codex login' if the account isn’t ready.\")", []),
    ]:
        actual = [source[offset:offset + (3 if source[offset] == '.' else 1)]
                  for offset in display_punctuation_offsets(source)]
        if actual != expected:
            raise AssertionError(f'{source!r}: expected {expected}, got {actual}')
