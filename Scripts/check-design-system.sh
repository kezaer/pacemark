#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
exec python3 - <<'PY'
from bisect import bisect_right
from collections import Counter, defaultdict
from pathlib import Path

import re
import sys

sys.path.insert(0, "Scripts")
from swift_copy import swift_lexemes

allowlist = Path("Scripts/design-system-allowlist.txt")
allow = Counter()
for entry in allowlist.read_text().splitlines():
    if entry and not entry.startswith("#"):
        path, rest = entry.split("|", 1)
        rule, count, reason = rest.rsplit("|", 2)
        key = (path, rule)
        assert reason.strip() and int(count) > 0 and key not in allow, entry
        allow[key] = int(count)

spacing_allowlist = Path("Scripts/design-system-spacing-allowlist.txt")
spacing_allow = Counter()
for entry in spacing_allowlist.read_text().splitlines():
    if entry and not entry.startswith("#"):
        path, argument, expression, count, reason = entry.split("\t")
        key = (path, argument, re.sub(r"\s+", "", expression))
        assert reason.strip() and int(count) > 0 and key not in spacing_allow, entry
        spacing_allow[key] = int(count)

dimension_number = re.compile(
    r"[+-]?\s*(?:0[xX][\da-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|"
    r"\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?)"
)
swift_call = re.compile(r"(?P<name>\.?\b[A-Za-z_]\w*)(?:<(?:[^<>{}=\n()]|<[^<>{}=\n()]+>)+>)?[?!]?\s*\(")
swift_signature = re.compile(
    r"\bfunc\s+" + swift_call.pattern + r"|(?<![\w.])(?:init|subscript)[?!]?\s*\("
)
spacing_labels = {"spacing", "horizontalSpacing", "verticalSpacing"}
dimension_labels = {"width", "height", "cornerRadius", "radius"}
frame_dimensions = {"minWidth", "idealWidth", "maxWidth", "minHeight", "idealHeight", "maxHeight"}
uneven_radii = {"topLeadingRadius", "topTrailingRadius", "bottomLeadingRadius", "bottomTrailingRadius"}
checks = {
    "font": r"(?:\bFont|\.font\(\s*)\.system\(\s*size:\s*[^,)]+",
    "colour": r"\bColor\(\s*(?:red|white):",
    "divider": r"\b(?:LedgerDivider|PDSDivider)\s*\(",
    "native-divider": r"\bDivider\s*\(",
    "help": r"\.help\(",
    "raw-switch": r"\.toggleStyle\(\s*\.switch\s*\)",
    "raw-disclosure": r"\bDisclosureGroup\s*\(",
    "link-action": r"\.buttonStyle\(\s*\.link\s*\)",
    "bare-button-style": r"\.buttonStyle\(\s*\.(?:plain|borderless|bordered)\s*\)",
}
popover = {"UsageBarView", "IdentityRow", "APISpendSectionView", "ProviderCardView",
           "CompactAccountRow", "CopyFeedbackButton", "StatusSentence", "APISpendRow",
           "CardRowAction", "IdentityCapsule", "PlanCapsule", "SkeletonMeter", "MeterGauge"}
heading_files = {"PDS", "SettingsLedgerChrome", "MenuBarMeterTable", "LedgerSectionView"}
heading_transforms = r"Text\([^()\n]*\.uppercased\(\)|\.textCase\(\s*\.uppercase\b|\.tracking\("
# Mask strings and comments together so a URL inside a Swift literal cannot end the line.
tokens = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/')


def group_end(code, start):
    """Find a closing delimiter after Swift strings and comments have been masked."""
    opening = code[start]
    closing = {"(": ")", "{": "}", "[": "]"}[opening]
    depth = 1
    for index in range(start + 1, len(code)):
        depth += (code[index] == opening) - (code[index] == closing)
        if depth == 0:
            return index + 1
    return len(code)


def after_space(code, start):
    return start + len(code[start:]) - len(code[start:].lstrip())


def argument_end(code, start):
    """Stop at the next argument boundary, skipping nested calls and collections."""
    end = start
    while end < len(code) and code[end] not in ",)":
        end = group_end(code, end) if code[end] in "({[" else end + 1
    return end


def call_arguments(code, start):
    while start < len(code) and code[start] != ")":
        end = argument_end(code, start)
        label = re.match(r"\s*(\w+)\s*:", code[start:end])
        yield (label[1], start + label.end(), end) if label else (None, start, end)
        if code[end:end + 1] != ",":
            break
        start = end + 1


def case_patterns(code):
    for case in re.finditer(r"\bcase\s+", code):
        start = end = case.end()
        while end < len(code) and code[end] not in ":={\n":
            if code.startswith(" where ", end):
                break
            end = group_end(code, end) if code[end] in "([" else end + 1
        yield start, end


def spacing_arguments(code):
    non_calls = [*case_patterns(code)]
    non_calls.extend((signature.start(), group_end(code, signature.end() - 1))
                     for signature in swift_signature.finditer(code))
    calls = sorted(
        [*swift_call.finditer(code), *re.finditer(r"(?P<name>[\])])\s*\(", code)],
        key=lambda match: match.start(),
    )
    seen = set()
    for match in calls:
        name = match["name"]
        owner = name.lstrip(".")
        if any(start <= match.start() < end for start, end in non_calls):
            continue
        for label, start, end in call_arguments(code, match.end()):
            if start in seen:
                continue
            if name == ".padding":
                argument = "padding"
            elif label in spacing_labels:
                argument = label
            elif (label in dimension_labels
                    or (name == ".frame" and label in frame_dimensions)
                    or (owner == "Spacer" and label == "minLength")
                    or (owner == "EdgeInsets" and label in {"top", "leading", "bottom", "trailing"})
                    or (owner in {"UnevenRoundedRectangle", "RectangleCornerRadii"} and label in uneven_radii)):
                argument = label if name in {"]", ")"} else f"{owner}.{label}"
            else:
                continue
            seen.add(start)
            yield argument, start, end


def is_dimension_literal(expression):
    while expression.startswith("(") and expression.endswith(")") and group_end(expression, 0) == len(expression):
        expression = expression[1:-1].strip()
    return dimension_number.fullmatch(expression) is not None


def modifiers(code, start):
    """Read consecutive modifiers, skipping each argument list and trailing closure."""
    while match := re.match(r"\s*\.(\w+)\s*", code[start:]):
        yield match[1]
        start += match.end()
        if code[start:start + 1] == "(":
            start = after_space(code, group_end(code, start))
        if code[start:start + 1] == "{":
            start = group_end(code, start)


quota_collection = re.compile(r"\.(?:windows|detailWindows|placedWindows)\b")
quota_type = r"(?:UsageWindow|LedgerRowRecipe\.Window)"
quota_fields = re.compile(r"\.(?:utilization|resetsAt)\b")
quota_keypath = re.compile(r"\bid\s*:\s*\\[^,)]*\.window\.kind\b")
quota_renderer = re.compile(r"\b(?:UsageBarView|MeterGauge|LedgerPaceBar|detailRow)\s*\(")
for_each = re.compile(r"\bForEach\s*\(")


def loop_end(code, arguments_end):
    closure = after_space(code, arguments_end)
    return group_end(code, closure) if code[closure:closure + 1] == "{" else arguments_end


def without_nested_loops(code):
    pieces = []
    position = 0
    while nested := for_each.search(code, position):
        pieces.append(code[position:nested.start()])
        position = loop_end(code, group_end(code, nested.end() - 1))
    return " ".join([*pieces, code[position:]])


def quota_layouts(code):
    # Record lexical scopes once. A binding in a sibling or child block cannot
    # classify a collection at the current call site.
    scope_starts, scopes, parents = [-1], [0], [None]
    current = 0
    for brace in re.finditer(r"[{}]", code):
        if brace[0] == "{":
            parents.append(current)
            current = len(parents) - 1
        else:
            current = parents[current] or 0
        scope_starts.append(brace.start())
        scopes.append(current)

    def scope_at(offset):
        return scopes[bisect_right(scope_starts, offset) - 1]

    type_scopes = {
        scope_at(declaration.end() - 1)
        for declaration in re.finditer(r"\b(?:actor|class|enum|extension|struct)\s+\w+[^{}\n]*\{", code)
    }
    bindings = defaultdict(dict)
    declarations = re.compile(
        r"\b(?:let|var)\s+(\w+)(?:\s*:\s*([^=\n;{}]+))?"
        r"(?:\s*=\s*([^\n;{}]+(?:\n[ \t]*\.[^\n;{}]+)*))?"
    )
    conditionals = {
        conditional.end()
        for conditional in re.finditer(r"\b(?:if|while)\s+(?=(?:let|var)\s+)", code)
    }
    for binding in declarations.finditer(code):
        name, annotation, value = binding.groups()
        scope = scope_at(binding.start())
        if binding.start() in conditionals:
            body = after_space(code, binding.end())
            if code[body:body + 1] == "{":
                scope = scope_at(body)
        bindings[scope][name] = (annotation or "", value or "")
    for function in re.finditer(r"\b(?:func\s+\w+|init)\s*\(", code):
        end = group_end(code, function.end() - 1)
        body = re.match(r"[^{}\n]*\{", code[end:])
        if body:
            local = bindings[scope_at(end + body.end() - 1)]
            for parameter in re.finditer(r"\b(\w+)\s*:\s*(\[[^\]\n]+\]|\w+)", code[function.end():end]):
                local.setdefault(parameter[1], (parameter[2], ""))

    def uses_quota_data(expression, scope, visited):
        if quota_collection.search(expression):
            return True
        reference = re.fullmatch(r"(self\s*\.\s*)?(\w+)", expression.strip())
        if not reference:
            return False
        member, name = reference.groups()
        if member:
            while scope is not None and scope not in type_scopes:
                scope = parents[scope]
            if scope is None or name not in bindings[scope]:
                return False
        while scope is not None and name not in bindings[scope]:
            scope = parents[scope]
        key = scope, name
        if scope is None or key in visited:
            return False
        annotation, value = bindings[scope][name]
        return bool(re.fullmatch(rf"\s*\[\s*{quota_type}\s*\]\s*", annotation)) or uses_quota_data(
            value, scope, visited | {key}
        )

    for match in for_each.finditer(code):
        start = match.end()
        end = group_end(code, start - 1)
        collection = code[start:argument_end(code, start)]
        arguments = code[start + len(collection):end]
        body = without_nested_loops(code[start + len(collection):loop_end(code, end)])
        if (uses_quota_data(collection, scope_at(match.start()), set()) or quota_fields.search(body)
                or quota_keypath.search(arguments) or re.search(rf"\b{quota_type}\b", body)
                or quota_renderer.search(body)):
            yield match, re.sub(r"\s+", "", collection)


help_call = re.compile(r"\b(PDS\w+|SettingsLedgerHelp|SettingsHelpText)\s*\(")
positional_help = {"PDSHelpText", "PDSEmptyState", "SettingsLedgerHelp", "SettingsHelpText"}
error_copy = re.compile(r"\b(?:couldn[’']t|can[’']t|failed|paused)\b", re.I)


def help_errors(code, literals):
    for match in help_call.finditer(code):
        for index, (label, start, end) in enumerate(call_arguments(code, match.end())):
            if label not in {"help", "message"} and not (
                    index == 0 and match[1] in positional_help and label in {None, "text"}):
                continue
            argument = literals[start:end].strip()
            if not argument or argument in {"nil", ".none"}:
                continue
            lexemes = swift_lexemes(argument, nested=True)
            if any(error_copy.search(argument[low:high]) for literal in lexemes for low, high in literal.parts):
                yield "help-as-error", match
            elif not (len(lexemes) == 1 and lexemes[0].parts and not lexemes[0].interpolated
                      and lexemes[0].start == 0 and lexemes[0].end == len(argument)):
                # Computed text can carry errors from another layer.
                expression = re.sub(r"\s+", "", code[start:end]) or " ".join(argument.split())
                yield f"help-as-error:{expression}", match


destructive_title = re.compile(r"^(?:Forget|Remove|Delete|Erase|Sign Out|Use Reset)\b", re.I)
button_title = r'"((?:\\.|[^"\\\n])*)"'


def destructive_actions(code, literals):
    actions = []
    bindings = set()
    scopes = [(m.end() - 1, group_end(code, m.end() - 1)) for m in
              re.finditer(r"\b(?:func\s+\w+|var\s+\w+\s*:\s*some\s+View\b)[^{}]*\{", code)]

    def scope_at(offset):
        return next((start for start, end in reversed(scopes) if start < offset < end), None)

    for modal in re.finditer(r"\.(alert|confirmationDialog|popover)\s*\(", code):
        end = group_end(code, modal.end() - 1)
        start = after_space(code, end)
        label = re.match(r"actions:\s*", code[start:])
        if label:
            start += label.end()
        if code[start:start + 1] != "{":
            continue
        finish = group_end(code, start)
        if modal[1] == "popover":
            if not re.match(r"\s*PDSConfirm\s*\(", code[start + 1:finish - 1]):
                continue
        else:
            actions.append((start, finish))
        binding = re.search(r"\b(isPresented|item):\s*\$([\w.]+)", code[modal.end():end])
        if binding and (scope := scope_at(modal.start())) is not None:
            bindings.add((binding[1], binding[2], scope))

    for button in re.finditer(r"\bButton\s*(?=[({])", code):
        start = button.end()
        end = group_end(code, start)
        title = re.match(r"\s*" + button_title, literals[start + 1:end]) if code[start] == "(" else None
        arguments = code[start + 1:end - 1] if code[start] == "(" else ""
        action = start if code[start] == "{" else after_space(code, end)
        body_end = group_end(code, action) if code[action:action + 1] == "{" else end
        if not title:
            label = re.match(r"\s*label:\s*\{\s*(?:Label|Text)\(\s*" + button_title, literals[body_end:])
            title = label
        title = title[1] if title else ""
        if not destructive_title.match(title) and not re.search(r"\brole:\s*\.destructive\b", arguments):
            continue
        if re.search(r"\brole:\s*\.destructive\b", arguments) and any(start < button.start() < end for start, end in actions):
            continue
        body = code[action + 1:body_end - 1] if code[action:action + 1] == "{" else ""
        scope = scope_at(button.start())
        if any(owner == scope and re.fullmatch(
            rf"\s*(?:self\.)?{re.escape(name)}\s*=\s*"
            + (r"true" if kind == "isPresented" else r"(?!nil\b)\w+(?:\.\w+)*") + r"\s*;?\s*", body
        ) for kind, name, owner in bindings):
            continue
        yield f"destructive-confirm:{title}" if title else "destructive-confirm", button

    for button in re.finditer(r'\.addButton\(\s*withTitle:\s*' + button_title, literals):
        if not destructive_title.match(button[1]):
            continue
        end = group_end(code, code.index("(", button.start()))
        if re.match(r"\s*\.hasDestructiveAction\s*=\s*true\b", code[end:]):
            continue
        line = code[code.rfind("\n", 0, button.start()) + 1:button.start()]
        binding = re.fullmatch(r"\s*(?:let|var)\s+(\w+)\s*=\s*\w+", line)
        if binding and re.match(rf"\s*{binding[1]}\.hasDestructiveAction\s*=\s*true\b", code[end:]):
            continue
        yield "nsalert-destructive", button


def controls(code, literals):
    pds_picker_styles = {"pdsSegmented", "pdsFormPicker", "pdsCellMenu"}
    for match in re.finditer(r"\b(Picker|Menu|SettingsPopUpMenu)\s*([({])", code):
        name, opening = match.groups()
        start = match.end() - 1
        end = group_end(code, start)
        body = code[start + 1:end - 1]
        if name == "SettingsPopUpMenu":
            if re.search(r"\bsummary\s*:", body):
                yield "checklist-popup", match
            continue
        closure = start if opening == "{" else after_space(code, end)
        if code[closure:closure + 1] == "{":
            end = group_end(code, closure)
            body = code[closure + 1:end - 1]
        if name == "Menu":
            menu_literals = literals[closure + 1:end - 1] if code[closure:closure + 1] == "{" else ""
            if re.search(r"\bToggle\s*\(", body) or re.search(r'\bsystem(?:Name|Image):\s*"checkmark"', menu_literals):
                yield "menu-multiselect", match
            label = re.match(r"\s*label:\s*\{", code[end:])
            if label:
                end = group_end(code, end + label.end() - 1)
            if "pdsCellMenu" in modifiers(code, end) and re.search(r"\bButton\s*[(\{][\s\S]*?\bset\w+\s*\(", body):
                yield "action-menu-choice", match
            continue
        # A Picker can have a labelled trailing closure before the modifier chain.
        label = re.match(r"\s*(?:label|currentValueLabel):\s*\{", code[end:])
        while label:
            end = group_end(code, end + label.end() - 1)
            label = re.match(r"\s*(?:label|currentValueLabel):\s*\{", code[end:])
        styles = set(modifiers(code, end))
        if not styles & pds_picker_styles:
            yield "raw-picker", match
        if "pdsSegmented" in styles:
            # Dynamic collections need an audited bound; count static cases directly.
            for_each = list(re.finditer(r"\bForEach\s*\(\s*", body))
            count = len(re.findall(r"\bText\s*\(", body)) - len(for_each)
            for loop in for_each:
                literal = re.match(r"\[([^\[\]\n]*)\]\s*[,)]", body[loop.end():])
                count += 1 + literal[1].count(",") if literal else 5
            if count > 4:
                yield "segment-count", match

    for item in re.finditer(r"\b(?:let|var)\s+(\w+)\s*=\s*NSMenuItem\s*\(", code):
        for match in re.finditer(rf"\b{item[1]}\.state\s*=(?!=)", code):
            yield "menu-multiselect", match
    yield from help_errors(code, literals)
    for match in re.finditer(r'"chevron\.right"[^\n]*(?:\n[^\n]*){0,3}\.rotationEffect\(', literals):
        yield "raw-disclosure", match
    small_words = {"a", "an", "and", "as", "at", "by", "for", "in", "of", "on", "or", "the", "to", "with"}
    for match in re.finditer(r'\b(Button|addButton|Label)\(\s*(?:withTitle:\s*)?"((?:\\.|[^"\\\n])*)"', literals):
        kind, title = match.groups()
        # A Label can be read-only. Inspect literal labels only within a simple Button closure.
        if kind == "Label" and not re.search(r"\bButton\s*\{[^\n]*\}\s*label:\s*\{\s*$", code[:match.start()]):
            continue
        words = title.split()
        if any(word[0].islower() and word.rstrip("…?") not in small_words for word in words[1:]):
            yield "button-title-case", match
    yield from destructive_actions(code, literals)
    for string in tokens.finditer(literals):
        if string[0].startswith('"') and re.search(r"\bClick [A-Z]", string[0]):
            yield "click-copy", string


def raw_account_health_branches(code, path):
    """Catch branches on raw account freshness and failure policy."""
    bindings = re.findall(
        r"\b(\w+)\s*(?::\s*(?:Freshness|FailureReason)\b|=\s*[^\n{}]+\.freshness\b)", code
    )
    raw_value = r"(?:Freshness|FailureReason)\b|\.freshness\b"
    if bindings:
        raw_value += r"|\b(?:" + "|".join(map(re.escape, sorted(set(bindings)))) + r")\b"
    for match in re.finditer(r"\bswitch\s+([^{}]+)\{", code):
        subject = match[1].strip()
        if path.name == "UsageBarView.swift" and subject == "window.freshness":
            continue  # Per-window provenance is a separate display input.
        if re.search(raw_value, subject):
            yield match
    yield from re.finditer(
        r"\bcase\s+(?:(?:let|var)\s+)?(?:Freshness|FailureReason)?\."
        r"(?:notLoggedIn|needsReauth|scopeDenied|decode|providerSetup|transient)\b"
        r"|\bFreshness\.stale\b|\.isPermanent\b",
        code,
    )
    states = r"(?:Freshness)?\.(?:live|pending|stale)\b"
    freshness = r"\b(?:[\w.]+(?:\([^\n{}]*?\))?\.)?freshness\b"
    if bindings:
        freshness += r"|\b(?:" + "|".join(map(re.escape, sorted(set(bindings)))) + r")\b"
    for match in re.finditer(
        rf"(?:{freshness})\s*[!=]=\s*{states}|{states}\s*[!=]=\s*(?:{freshness})"
        rf"|\bcase\s+(?:(?:let|var)\s+)?{states}(?:\([^\n]*?\))?\s*=\s*(?:{freshness})",
        code,
    ):
        if path.name == "UsageBarView.swift" and match[0] == "case .stale = freshness":
            continue  # Per-window provenance.
        yield match


def system_ink(code):
    style = re.compile(r"\s*(?:(?:SwiftUI\s*\.\s*)?(?:Color|HierarchicalShapeStyle)\s*)?\.\s*(?:secondary|tertiary)\s*")
    for match in re.finditer(r"\.foreground(?:Style|Color)\s*\(", code):
        for _, start, end in call_arguments(code, match.end()):
            if style.fullmatch(code[start:end]):
                yield match


def violations(path, code, literals):
    native_text_measurement = (
        r"\.\s*(?:size\s*\(\s*(?:withAttributes\s*:|\))|boundingRect\s*\()"
        r"|\b(?:CTLineGetTypographicBounds|CTTypesetterSuggestLineBreak|CTFramesetterSuggestFrameSizeWithConstraints"
        r"|CTFontGetAdvancesForGlyphs|NSTextLayoutManager|NSLayoutManager)\b"
    )
    if path != Path("Sources/PacemarkSharedUI/FontMetrics.swift"):
        for match in re.finditer(native_text_measurement, code):
            yield "native-text-measurement", match, "measure SwiftUI subviews in layout; use FontMetrics for native artwork"
        measured_helpers = (
            r"\bPacemarkFontMetrics\s*\.\s*(?:textWidth|lineAdvance|fittedWidth|nativeLabelSize"
            r"|nativeLineHeight|nativeWrappedLineCount|shapedLineCount)\b"
            r"|\b(?:CTLineGetBoundsWithOptions|CTLineGetImageBounds|CTFontGetBoundingRectsForGlyphs"
            r"|CTRunGetTypographicBounds|PDSFittedText)\s*\("
        )
        for match in re.finditer(measured_helpers, code):
            name = re.sub(r"\s+", "", match[0]).removesuffix("(")
            yield f"native-text-measurement:{name}", match, f"{name} requires an existing artwork or preflight allowance"
    reset_formatters = r"\bResetClockFormatter\s*\.|\bCountdown\s*\.\s*(?:string|shortString|spokenReset|reset\w*)\b"
    for match in re.finditer(reset_formatters, code):
        yield "reset-presentation", match, "use PacemarkCore ResetPresentation for quota readings"
    for match in raw_account_health_branches(code, path):
        yield "account-health", match, "use PacemarkCore AccountHealth"
    if path.stem in heading_files:
        for match in re.finditer(heading_transforms, code):
            yield "heading-case", match, "use sentence-case headings with default tracking"
    for match in system_ink(code):
        yield "system-ink", match, "use PDS ink or ProviderStyle text ink"
    for match, collection in quota_layouts(code):
        yield f"quota-layout:{collection}", match, "use LedgerAccountPresentation for account quota layout"
    for rule, pattern in checks.items():
        if rule == "help" and "Ledger" not in path.parts and path.stem not in popover and not path.stem.startswith("Popover"):
            continue
        for match in re.finditer(pattern, code):
            actual_rule = rule
            if rule == "font" and re.search(r"size:\s*(?:[a-zA-Z]|\d+ \* scale)", match[0]):
                actual_rule = "scaled-font"
            yield actual_rule, match, match[0].strip()
    for rule, match in controls(code, literals):
        detail = rule.partition(":")[2] or match[0].splitlines()[0].strip()
        yield rule, match, detail


errors = []
seen = Counter()
spacing_seen = Counter()
paths = [Path("Sources/PacemarkApp/PacemarkImportNotice.swift")]
for folder in ("Sources/PacemarkApp/UI", "Sources/PacemarkSharedUI"):
    paths.extend(Path(folder).rglob("*.swift"))
for path in sorted(path for path in paths if path.is_file()):
    source = path.read_text()
    code, literals = list(source), list(source)
    for lexeme in swift_lexemes(source):
        blank = re.sub(r"[^\n]", " ", source[lexeme.start:lexeme.end])
        code[lexeme.start:lexeme.end] = blank
        if not lexeme.parts:
            literals[lexeme.start:lexeme.end] = blank
    code, literals = "".join(code), "".join(literals)
    for rule, match, detail in violations(path, code, literals):
        key = str(path), rule
        seen[key] += 1
        if seen[key] > allow[key]:
            n = code.count("\n", 0, match.start()) + 1
            errors.append(f"{path}:{n}: {rule.partition(':')[0]}: {detail}")
    for argument, start, end in spacing_arguments(code):
        start = after_space(code, start)
        expression = code[start:end].strip()
        if not is_dimension_literal(expression):
            continue
        key = str(path), argument, re.sub(r"\s+", "", expression)
        spacing_seen[key] += 1
        if spacing_seen[key] > spacing_allow[key]:
            n = code.count("\n", 0, start) + 1
            snippet = " ".join(expression.split())
            errors.append(f"{path}:{n}: spacing: {argument} uses {snippet!r}. Use a layout token.")
for (path, argument, expression), count in (spacing_allow - spacing_seen).items():
    errors.append(f"{spacing_allowlist}: remove {count} unused exception(s) for {path} {argument} {expression!r}")
for (path, rule), count in (allow - seen).items():
    errors.append(f"{allowlist}: remove {count} unused exception(s) for {path} {rule}")
if errors:
    sys.exit("\n".join(errors))
print("Design system checks passed.")
PY
