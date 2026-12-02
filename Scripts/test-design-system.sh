#!/bin/sh
set -eu
scripts=$(cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts" "$fixture/Sources/PacemarkApp/UI"
cp "$scripts/check-design-system.sh" "$fixture/Scripts/"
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
cat > "$shared/Accepted.swift" <<'SWIFT'
PDSHelpText("Choose a folder.")
PDSStatusLine(result)
Text("Loading").foregroundStyle(PDS.Ink.inkSecondary)
cell("source", width: Metrics.sourceWidth)
// RoundedRectangle(cornerRadius: 17)
let sample = "cell(width: 42)"
ForEach(draftWindows) { row in WindowName(row) }
SWIFT
cat > "$ui/Baseline.swift" <<'SWIFT'
Toggle("Enabled", isOn: $enabled).toggleStyle(.switch)
sourceCell(width: 108)
SWIFT
allowlist="$fixture/Scripts/design-system-allowlist.txt"
spacing="$fixture/Scripts/design-system-spacing-allowlist.txt"
printf '%s\n' 'Sources/PacemarkApp/UI/Baseline.swift|raw-switch|1|Uses native chrome.' > "$allowlist"
printf 'Sources/PacemarkApp/UI/Baseline.swift\tsourceCell.width\t108\t1\tMeasured cell.\n' > "$spacing"
"$fixture/Scripts/check-design-system.sh"

cat >> "$ui/Baseline.swift" <<'SWIFT'
Toggle("Another", isOn: $another).toggleStyle(.switch)
sourceCell(width: 108)
SWIFT
cat > "$shared/Bypasses.swift" <<'SWIFT'
VStack(spacing: 14) { cell("source", width: 108) }
widget(height: 0x24, cornerRadius: 2 * Scale.base, radius: 0.5)
GenericWidget<Int>(width: 24)
Text("Item").foregroundStyle(
    Ink.primary, .tertiary
)
PDSHelpText("Pacemark couldn’t read this source.")
PDSHelpText(renamed)
SettingsHelpText(text: state.message)
SettingsLedgerHelp("Details: \(renamed)")
SettingsLedgerHelp(enabled ? "No accounts yet." : "Couldn’t read accounts.")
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
for argument in spacing cell.width widget.height widget.cornerRadius widget.radius width; do
    grep -F "spacing: $argument uses" "$fixture/errors"
done
test "$(grep -c 'PacemarkImportNotice.swift:1:' "$fixture/errors")" = 2
test "$(grep -c 'system-ink:' "$fixture/errors")" = 2
test "$(grep -c 'help-as-error:' "$fixture/errors")" = 5
test "$(grep -c 'quota-layout:' "$fixture/errors")" = 4
test "$(wc -l < "$fixture/errors" | tr -d ' ')" = 20

rm "$ui/Baseline.swift" "$shared/Bypasses.swift" "$fixture/Sources/PacemarkApp/PacemarkImportNotice.swift"
if "$fixture/Scripts/check-design-system.sh" > "$fixture/errors" 2>&1; then
    echo 'The unused exceptions unexpectedly passed.' >&2
    exit 1
fi
grep -F "remove 1 unused exception(s) for Sources/PacemarkApp/UI/Baseline.swift raw-switch" "$fixture/errors"
grep -F "remove 1 unused exception(s) for Sources/PacemarkApp/UI/Baseline.swift sourceCell.width '108'" "$fixture/errors"
test "$(wc -l < "$fixture/errors" | tr -d ' ')" = 2
