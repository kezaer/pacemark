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
