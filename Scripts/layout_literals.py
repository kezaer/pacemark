"""Find numeric layout inputs outside named dimension owners."""
import argparse
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
import re
import unittest

from swift_copy import swift_lexemes


NUMBER = r'(?:0[xX][\da-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?)'
TOKEN = re.compile(rf'(?P<name>[A-Za-z_]\w*)|(?P<number>{NUMBER})|(?P<symbol>[^\s])')
OWNER = re.compile(r'^(?:PDS|\w*(?:Metrics|Dimensions|LayoutTokens))$')
CORE_LAYOUT = re.compile(r'(?:Layout|Sizing|Metrics|MeterTuning|LedgerRowRecipe|AccountColumnsPlan)')
SPACING = {'spacing', 'horizontalSpacing', 'verticalSpacing'}
FRAME = {'width', 'height', 'minWidth', 'minHeight', 'idealWidth', 'idealHeight', 'maxWidth', 'maxHeight'}
INSETS = {'top', 'leading', 'bottom', 'trailing', 'left', 'right'}
COORDINATES = {'x', 'y', 'dx', 'dy'}
DIMENSIONS = {
    'frame': FRAME, 'containerRelativeFrame': {'spacing'}, 'setFrame': set(),
    'offset': COORDINATES, 'position': COORDINATES, 'baselineOffset': set(),
    'CGPoint': COORDINATES, 'NSPoint': COORDINATES, 'CGRect': FRAME | COORDINATES,
    'NSRect': FRAME | COORDINATES, 'CGSize': FRAME, 'NSSize': FRAME,
    'insetBy': COORDINATES, 'offsetBy': COORDINATES,
    'EdgeInsets': INSETS, 'NSEdgeInsets': INSETS, 'UIEdgeInsets': INSETS,
    'Spacer': {'minLength'}, 'GridItem': {'spacing'},
    'RoundedRectangle': {'cornerRadius'}, 'UnevenRoundedRectangle': {
        'topLeadingRadius', 'topTrailingRadius', 'bottomLeadingRadius', 'bottomTrailingRadius'
    }, 'stroke': {'lineWidth'}, 'strokeBorder': {'lineWidth'},
    'StrokeStyle': {'lineWidth', 'dash', 'dashPhase'},
    'shadow': {'radius', 'x', 'y'}, 'cornerRadius': set(),
}
UNLABELED = {'padding', 'safeAreaPadding', 'contentMargins', 'baselineOffset', 'position', 'offset',
             'cornerRadius', 'setFrame', 'setFrameOrigin', 'setFrameTopLeftPoint', 'setContentSize',
             'NSMakeRect', 'NSMakePoint', 'NSMakeSize', 'NSEdgeInsetsMake'}
PROPERTIES = {'minSize', 'maxSize', 'contentMinSize', 'contentMaxSize', 'preferredContentSize',
              'frame', 'bounds', 'origin', 'size', 'width', 'height', 'cornerRadius', 'lineWidth'}


@dataclass(frozen=True)
class Token:
    value: str
    kind: str
    offset: int
    scope: tuple


def tokenize(source):
    masked = list(source)
    for lexeme in swift_lexemes(source):
        masked[lexeme.start:lexeme.end] = ['\n' if c == '\n' else ' ' for c in source[lexeme.start:lexeme.end]]
    scope = []
    tokens = []
    for match in TOKEN.finditer(''.join(masked)):
        value = match[0]
        tokens.append(Token(value, match.lastgroup, match.start(), tuple(scope)))
        if value == '{':
            scope.append(len(tokens) - 1)
        elif value == '}' and scope:
            scope.pop()
    return tokens


class Scan:
    def __init__(self, source):
        self.source = source
        self.tokens = tokenize(source)
        self.groups = {}
        self.owners = set()
        self.bindings = {}
        stack = []
        for index, token in enumerate(self.tokens):
            if token.value in ('(', '[', '{'):
                stack.append(index)
            elif token.value in (')', ']', '}') and stack:
                self.groups[stack.pop()] = index
            if token.value in ('enum', 'struct', 'class', 'extension') and OWNER.fullmatch(self.at(index + 1)):
                body = next((i for i in range(index + 2, len(self.tokens)) if self.at(i) in ('{', '}')), None)
                if body is not None and self.at(body) == '{':
                    self.owners.add(body)
        for index, token in enumerate(self.tokens):
            if token.value not in ('let', 'var') or not re.fullmatch(r'[A-Za-z_]\w*', self.at(index + 1)):
                continue
            equals = self.end(index + 2, stop={'=', '{', '}', ';', ','})
            if self.at(equals) == '=' and self.at(equals + 1) != '=':
                self.bindings.setdefault(self.at(index + 1), []).append((index, equals + 1, self.end(equals + 1)))

    def at(self, index):
        return self.tokens[index].value if 0 <= index < len(self.tokens) else ''

    def end(self, start, *, stop=frozenset({';', ',', '}', ')'})):
        i = start
        while i < len(self.tokens) and self.at(i) not in stop:
            if i > start and '\n' in self.source[self.tokens[i - 1].offset:self.tokens[i].offset]:
                if self.at(i) not in ('.', '?', ':', '+', '-', '*', '/', '%', '>', '<') and self.at(i - 1) not in (
                    '=', '.', '?', ':', '+', '-', '*', '/', '%', '>', '<'
                ):
                    break
            i = self.groups.get(i, i) + 1
        return i

    def arguments(self, opening):
        closing = self.groups[opening]
        start = opening + 1
        while start < closing:
            end = start
            while end < closing and self.at(end) != ',':
                end = self.groups.get(end, end) + 1
            has_label = self.at(start + 1) == ':'
            yield (self.at(start) if has_label else '', start + 2 if has_label else start, end)
            start = end + 1

    def literal(self, start, end, visited=frozenset()):
        for i in range(start, end):
            token = self.tokens[i]
            if token.kind == 'number':
                return []
            qualified_locally = self.at(i - 2) in {'Self', 'self'} and self.at(i - 1) == '.'
            if token.kind != 'name' or (self.at(i - 1) == '.' and not qualified_locally) or self.at(i + 1) in (':', '.'):
                continue
            for decl, lo, hi in reversed(self.bindings.get(token.value, [])):
                scope = self.tokens[decl].scope
                if (decl >= i and not qualified_locally) or token.scope[:len(scope)] != scope or decl in visited:
                    continue
                # Only constants declared directly in a metrics owner are tokens.
                if scope and scope[-1] in self.owners:
                    break
                match = self.literal(lo, hi, visited | {decl})
                if match is not None:
                    return [token.value, *match]
                break
        return None

    def findings(self):
        for i, t in enumerate(self.tokens):
            if self.at(i + 1) == '(' and i + 1 in self.groups and self.at(i - 1) != 'func':
                for label, start, end in self.arguments(i + 1):
                    if (label in SPACING or label in DIMENSIONS.get(t.value, ()) or
                            t.value in UNLABELED and (not label or label in {'length', 'insets'})):
                        yield from self.finding(f'{t.value}.{label}' if label else t.value, start, end)
            if (t.value in PROPERTIES and self.at(i - 1) == '.' and
                    self.at(i + 1) == '=' and self.at(i + 2) != '='):
                yield from self.finding(f'assign.{t.value}', i + 2, self.end(i + 2))

    def finding(self, role, start, end):
        if start >= end:
            return
        if self.at(start) in DIMENSIONS and self.groups.get(start + 1) == end - 1:
            return  # The nested geometry constructor reports each dimension separately.
        via = self.literal(start, end)
        if via is not None:
            expression = ''.join(token.value for token in self.tokens[start:end])
            yield role, expression, self.source.count('\n', 0, self.tokens[start].offset) + 1, via


def source_paths():
    src = Path('Sources')
    yield from sorted((src / 'PacemarkApp').rglob('*.swift'))
    yield from sorted((src / 'PacemarkSharedUI').rglob('*.swift'))
    yield from sorted(path for path in (src / 'PacemarkCore').rglob('*.swift') if CORE_LAYOUT.search(path.stem))


def allowlist(path):
    result = Counter()
    for line in path.read_text().splitlines():
        if line and not line.startswith('#'):
            file, role, expression, count, reason = line.split('\t')
            key = file, role, expression
            if key in result or int(count) <= 0 or not reason.strip():
                raise ValueError(f'Invalid exception: {line}')
            result[key] = int(count)
    return result


class LexerTests(unittest.TestCase):
    def test_raw_and_transitive_aliases(self):
        source = '''
            let first: CGFloat = 4
            let mixed = PDS.Space.s +
                first
            HStack(spacing: mixed) { Text("4, 8") }
                .padding(.leading, -2.5)
                .frame(width: CGFloat(72))
            window.setContentSize(NSSize(width: mixed, height: .zero))
        '''
        self.assertEqual([(role, value, via) for role, value, _, via in Scan(source).findings()], [
            ('HStack.spacing', 'mixed', ['mixed', 'first']),
            ('padding', '-2.5', []), ('frame.width', 'CGFloat(72)', []),
            ('NSSize.width', 'mixed', ['mixed', 'first']),
        ])

    def test_scope_zero_ratios_and_comments(self):
        source = '''
            enum CardMetrics { static let gap = 8 }
            let gap = CardMetrics.gap
            func one() { let gap = 0; Text("x").padding(gap) }
            func two() { Text("x").padding(gap) }
            let ratio = 0.75 /* .padding(999) /* nested */ */
            view.offset(x: width * ratio, y: .zero)
            view.scaleEffect(0.75)
            window.contentMinSize = NSSize(width: 720, height: 600)
        '''
        self.assertEqual([(role, value) for role, value, _, _ in Scan(source).findings()], [
            ('padding', 'gap'), ('offset.x', 'width*ratio'),
            ('NSSize.width', '720'), ('NSSize.height', '600')
        ])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument('--report', action='store_true')
    modes.add_argument('--enforce', action='store_true')
    modes.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        return int(not unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(LexerTests)).wasSuccessful())
    expected = allowlist(Path('Scripts/layout-literals-allowlist.tsv'))
    seen = Counter()
    findings = 0
    for path in source_paths():
        for role, expression, line, via in Scan(path.read_text()).findings():
            key = str(path), role, expression
            seen[key] += 1
            if seen[key] <= expected[key]:
                continue
            findings += 1
            trace = f' via {" → ".join(via)}' if via else ''
            print(f'{path}:{line}: {role} uses {expression}{trace}')
    unused = expected - seen
    for (path, role, expression), count in unused.items():
        print(f'Unused allowance ({count}): {path} {role} {expression}')
    print(f'Layout literals [{"ENFORCE" if args.enforce else "REPORT"}]: {findings} findings, '
          f'{sum((seen & expected).values())} allowed, {sum(unused.values())} unused allowances')
    return int(args.enforce and (findings > 0 or bool(unused)))


if __name__ == '__main__':
    raise SystemExit(main())
