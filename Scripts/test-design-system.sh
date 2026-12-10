#!/bin/sh
set -eu
scripts=$(cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts" "$fixture/Sources/PacemarkApp/UI"
cp "$scripts/check-design-system.sh" "$scripts/swift_copy.py" "$fixture/Scripts/"
touch "$fixture/Scripts/design-system-allowlist.txt" "$fixture/Scripts/design-system-spacing-allowlist.txt"
ui="$fixture/Sources/PacemarkApp/UI"

cat > "$ui/Confirmed.swift" <<'SWIFT'
var body: some View {
    Button("Remove Key") { confirming = true }
        .confirmationDialog("Remove this key?", isPresented: $confirming) {
            Button("Remove Key", role: .destructive) { removeKey() }
        }
}
func nativeAlert() {
    let alert = NSAlert()
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Remove Key").hasDestructiveAction = true
    let erase = alert.addButton(withTitle: "Erase Cache")
    erase.hasDestructiveAction = true
}
SWIFT
"$fixture/Scripts/check-design-system.sh"

cat > "$ui/Reset.swift" <<'SWIFT'
let countdown = Countdown.string(to: deadline, now: now)
let clock = ResetClockFormatter.phrase(for: deadline, now: now)
SWIFT
if "$fixture/Scripts/check-design-system.sh" > "$fixture/errors" 2>&1; then
    echo 'The direct reset formatting fixtures unexpectedly passed.' >&2
    exit 1
fi
test "$(grep -c 'reset-presentation:' "$fixture/errors")" = 2
rm "$ui/Reset.swift"

cat > "$ui/Bypasses.swift" <<'SWIFT'
let unrelatedConfirmation = false
var body: some View {
    VStack {
        Button("Delete Login") { deleteLogin() }
        Button { removeKey() } label: { Label("Remove Key", systemImage: "trash") }
        Button("Erase Cache") { confirming = true; eraseCache() }
    }
    .alert("Information", isPresented: $confirming) { Button("OK") {} }
}
func otherView() -> some View {
    Button("Delete Profile", role: .destructive) { confirming = true }
}
func nativeAlerts() {
    let first = NSAlert()
    first.addButton(withTitle: "Remove Key").hasDestructiveAction = true
    first.addButton(withTitle: "Delete Login")
    let second = NSAlert()
    second.addButton(withTitle: "Cancel")
    second.addButton(withTitle: "Sign Out")
}
SWIFT
if "$fixture/Scripts/check-design-system.sh" > "$fixture/errors" 2>&1; then
    echo 'The destructive-action fixtures unexpectedly passed.' >&2
    exit 1
fi
for title in 'Delete Login' 'Remove Key' 'Erase Cache' 'Delete Profile'; do
    grep -F "destructive-confirm: $title" "$fixture/errors"
done
for title in 'Delete Login' 'Sign Out'; do
    grep -F "nsalert-destructive: .addButton(withTitle: \"$title\"" "$fixture/errors"
done
test "$(wc -l < "$fixture/errors" | tr -d ' ')" = 6

rm "$ui/Bypasses.swift"
cat > "$ui/Unclassified.swift" <<'SWIFT'
func check(_ snapshot: UsageSnapshot, reason: FailureReason) {
    let readingState = snapshot.freshness
    switch readingState { default: break }
    switch snapshot.freshness { default: break }
    switch reason { default: break }
    if case .stale(let failure) = snapshot.freshness { print(failure) }
    if snapshot.freshness == .live { return }
    guard .pending != snapshot.freshness else { return }
    guard case .live = readingState else { return }
    if case Freshness.stale(let failure) = readingState { print(failure) }
    if reason.isPermanent { return }
    guard case .pending = store.snapshot(for: account).freshness else { return }
}
SWIFT
if "$fixture/Scripts/check-design-system.sh" > "$fixture/errors" 2>&1; then
    echo 'Account health branching unexpectedly passed.' >&2
    exit 1
fi
test "$(grep -c 'account-health:' "$fixture/errors")" = 11

rm "$ui/Unclassified.swift"
shared="$fixture/Sources/PacemarkSharedUI"
mkdir -p "$shared"
cat > "$ui/WidthPrediction.swift" <<'SWIFT'
let width = (title as NSString).size (withAttributes: [.font: NSFont.systemFont(ofSize: 10)])
let bounds = (title as NSString).boundingRect(with: proposed, options: [], attributes: [:])
let count = CTTypesetterSuggestLineBreak(typesetter, 0, 90)
let size = PacemarkFontMetrics.nativeLabelSize(title, font: font)
let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
SWIFT
cat > "$shared/WidthPrediction.swift" <<'SWIFT'
let width = CTLineGetTypographicBounds(line, nil, nil, nil)
let layout = NSLayoutManager()
let attributedWidth = attributed.size().width
SWIFT
cp "$shared/WidthPrediction.swift" "$shared/FontMetrics.swift"
if "$fixture/Scripts/check-design-system.sh" > "$fixture/errors" 2>&1; then
    echo 'The native text measurement fixtures unexpectedly passed.' >&2
    exit 1
fi
test "$(grep -c 'native-text-measurement:' "$fixture/errors")" = 8
rm "$ui/WidthPrediction.swift" "$shared/WidthPrediction.swift"
"$fixture/Scripts/check-design-system.sh"
rm "$shared/FontMetrics.swift"
cat > "$shared/Accepted.swift" <<'SWIFT'
PDSHelpText("Choose a folder.")
PDSHelpText(#"A plain "quoted" explanation."#)
PDSHelpText("""
    Choose a folder.
    It will be tracked here.
    """)
PDSToggleRow(title: "Switch", help: "Enables readings.", isOn: $enabled)
PDSRow(help: nil)
PDSRow(help: selected || focused ? firstHelp : secondHelp)
PDSStatusLine(result)
Text("Loading").foregroundStyle(PDS.Ink.inkSecondary)
Text("Role").foregroundStyle(role == .secondary ? Color.primary : Color.secondary.opacity(0.8))
Text("Role").foregroundColor(guarded(.tertiary))
cell("source", width: Metrics.sourceWidth)
cell("source", width: count > 1 ? Metrics.wide : Metrics.compact)
cell("source", height: options[2].height, radius: 2 * Scale.base)
GenericWidget<Int>(spacing: Metrics.gap)
UnevenRoundedRectangle(topLeadingRadius: Metrics.radius)
func cell(width: CGFloat = 20, height: CGFloat = Size(width: 30).height) {}
struct Fixture {
    init?(height: CGFloat = 20) {}
}
if case .size(width: 20, height: 40) = event { consume(event) }
switch event {
case .size(width: 20, height: 40): consume(event)
default: break
}
// RoundedRectangle(cornerRadius: 17)
let sample = "cell(width: 42)"
ForEach(draftWindows) { row in WindowName(row) }
struct First {
    let rows: [UsageWindow] = snapshots.windows
}
struct Second {
    let rows = accounts
    func unrelated() {
        if let rows = selection.windows { consume(rows) }
        ForEach(rows) { item in Cell(item) }
        ForEach(records(named: "rows")) { item in Cell(item) }
    }
    func matchingParameter(rows: [Account]) {
        ForEach(rows) { item in Cell(item) }
    }
}
let readings: [UsageWindow] = snapshot.windows
ForEach(catalog(readings: names)) { item in Cell(item) }
SWIFT
cat > "$ui/Baseline.swift" <<'SWIFT'
Toggle("Enabled", isOn: $enabled).toggleStyle(.switch)
sourceCell(width: 108)
SWIFT
allowlist="$fixture/Scripts/design-system-allowlist.txt"
spacing="$fixture/Scripts/design-system-spacing-allowlist.txt"
printf '%s\n' 'Sources/PacemarkApp/UI/Baseline.swift|raw-switch|1|Uses native chrome.' > "$allowlist"
printf '%s\n' 'Sources/PacemarkSharedUI/Accepted.swift|help-as-error:selected||focused?firstHelp:secondHelp|1|Explains the current selection.' >> "$allowlist"
printf 'Sources/PacemarkApp/UI/Baseline.swift\tsourceCell.width\t108\t1\tMeasured cell.\n' > "$spacing"
"$fixture/Scripts/check-design-system.sh"

cat >> "$ui/Baseline.swift" <<'SWIFT'
Toggle("Another", isOn: $another).toggleStyle(.switch)
sourceCell(width: 108)
SWIFT
cat > "$shared/Bypasses.swift" <<'SWIFT'
VStack(spacing: 14) { cell("source", width: 108) }
widget(height: 0x24, cornerRadius: 7, radius: 0.5)
GenericWidget<Pair<Int, String>>(width: 24, spacing: 9)
UnevenRoundedRectangle(topLeadingRadius: 12, bottomTrailingRadius: 7)
RectangleCornerRadii(bottomLeadingRadius: 6, topTrailingRadius: 7)
cell("source", width: (36))
Text("Item").foregroundStyle(
    Ink.primary, .tertiary
)
Text("Item").foregroundColor(Color.secondary)
Text("Item").foregroundColor(.tertiary)
PDSHelpText("Pacemark couldn’t read this source.")
PDSHelpText(renamed)
SettingsHelpText(text: state.message)
SettingsLedgerHelp("Details: \(renamed)")
SettingsLedgerHelp(enabled ? "No accounts yet." : "Couldn’t read accounts.")
PDSHelpText("""
    Couldn’t read the folder.
    """)
PDSHelpText(#"Setup failed"#)
PDSHelpText("See \(instruction(fallback: "Couldn’t read the folder."))")
PDSHelpText(#"See \#(instruction(fallback: "Couldn’t read the folder."))"#)
PDSEmptyState(message: status)
PDSToggleRow(title: "Switch", help: #"Setup failed"#, isOn: $enabled)
PDSRow(help: status)
let values =
    snapshot
        .windows
let rows = values
ForEach(rows) { item in Cell(item) }
ForEach(untypedData, content: { item in Text(item.resetsAt.formatted()) })
ForEach(otherData) { item in
    ForEach(labels) { label in Text(label) }
    MeterGauge(recipe: item)
}
ForEach(accounts) { account in
    ForEach(account.windows) { item in Cell(item) }
}
struct Later {
    var body: some View {
        ForEach(output) { item in Cell(item) }
        let input = accounts
        ForEach(self.input) { item in Cell(item) }
    }
    let output = middle
    let middle = input
    let input: [UsageWindow] = usage
}
func typed(values: [UsageWindow]) {
    ForEach(values) { item in Cell(item) }
}
SWIFT
cat > "$fixture/Sources/PacemarkApp/PacemarkImportNotice.swift" <<'SWIFT'
VStack(spacing: 14) { Text("Welcome").foregroundStyle(SwiftUI.HierarchicalShapeStyle.secondary) }
SWIFT
if "$fixture/Scripts/check-design-system.sh" > "$fixture/errors" 2>&1; then
    echo 'The design-system bypass fixtures unexpectedly passed.' >&2
    exit 1
fi
grep -F 'Baseline.swift:3: raw-switch:' "$fixture/errors"
grep -F 'Baseline.swift:4: spacing: sourceCell.width' "$fixture/errors"
for argument in spacing cell.width widget.height widget.cornerRadius widget.radius GenericWidget.width UnevenRoundedRectangle.topLeadingRadius RectangleCornerRadii.bottomLeadingRadius; do
    grep -F "spacing: $argument uses" "$fixture/errors"
done
test "$(grep -c 'PacemarkImportNotice.swift:1:' "$fixture/errors")" = 2
test "$(grep -c 'system-ink:' "$fixture/errors")" = 4
test "$(grep -c 'help-as-error:' "$fixture/errors")" = 12
test "$(grep -c 'quota-layout:' "$fixture/errors")" = 7
test "$(wc -l < "$fixture/errors" | tr -d ' ')" = 38

rm "$ui/Baseline.swift" "$shared/Bypasses.swift" "$fixture/Sources/PacemarkApp/PacemarkImportNotice.swift"
if "$fixture/Scripts/check-design-system.sh" > "$fixture/errors" 2>&1; then
    echo 'The unused exceptions unexpectedly passed.' >&2
    exit 1
fi
grep -F "remove 1 unused exception(s) for Sources/PacemarkApp/UI/Baseline.swift raw-switch" "$fixture/errors"
grep -F "remove 1 unused exception(s) for Sources/PacemarkApp/UI/Baseline.swift sourceCell.width '108'" "$fixture/errors"
test "$(wc -l < "$fixture/errors" | tr -d ' ')" = 2
