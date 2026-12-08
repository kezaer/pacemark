#!/bin/bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
mkdir -p Scripts Tests/Fixtures .github/workflows Sources/PacemarkApp/UI/{Ledger,Settings}
cp "$scripts"/{check-product-rules.sh,product_rules.py,check-product-lints.sh,product_lints.py,swift_copy.py} Scripts/
touch Scripts/product-lints-allowlist.txt
git init --quiet

rejects() {
    local script=$1 expected=$2
    shift 2
    if "$script" "$@" > errors 2>&1; then
        echo "$script unexpectedly accepted: $expected" >&2
        exit 1
    fi
    grep -F "$expected" errors
}

cat > PRODUCT.md <<'RULES'
- **P1 Example.**
- **P2 Example.**
- **P16 Example.**
- **P18 Example.**
RULES
printf '# P16 Copy\n' > Scripts/check-pacemark-copy.sh
printf '# P18 CI\n' > .github/workflows/ci.yml
printf '{}\n' > Tests/Fixtures/product-defaults.json
git add PRODUCT.md Tests/Fixtures/product-defaults.json
git -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m baseline
base=$(git rev-parse HEAD)
cat > Tests/ExampleTests.swift <<'SWIFT'
// P1
@Test func freshDefaults() {}
// P20 does not cover P2.
@Test func staleRule() {}
SWIFT
rejects Scripts/check-product-rules.sh 'Missing product rule coverage: P2' "$base"
printf '\n@Test func testP2Upgrade() {}\n' >> Tests/ExampleTests.swift
Scripts/check-product-rules.sh "$base"
printf '{"choice":false}\n' > Tests/Fixtures/product-defaults.json
rejects Scripts/check-product-rules.sh 'Update PRODUCT.md in the same diff' "$base"
printf '\nExplain the default change.\n' >> PRODUCT.md
Scripts/check-product-rules.sh "$base"

printf '{"packaged":{"SUEnableAutomaticChecks":true,"SUAutomaticallyUpdate":false,"SUAllowsAutomaticUpdates":true}}\n' > Tests/Fixtures/product-defaults.json
python3 - <<'PYPLIST'
import json
import plistlib
from pathlib import Path

release = json.loads(Path("Tests/Fixtures/product-defaults.json").read_text())["packaged"]
development = dict(
    release, PacemarkBuildDescription="1.5.3-dev (abcdef0)",
    SUEnableAutomaticChecks=False, SUAllowsAutomaticUpdates=False,
)
for name, info in {
    "Release": release,
    "Development": development,
    "ReleaseWithoutAutomaticUpdates": dict(release, SUAllowsAutomaticUpdates=False),
    "ReleaseWithIntegerFlag": dict(release, SUAllowsAutomaticUpdates=1),
    "DevelopmentWithAutomaticUpdates": dict(development, SUAllowsAutomaticUpdates=True),
    "DevelopmentWithWrongCheckDefault": dict(development, SUEnableAutomaticChecks=True),
}.items():
    path = Path(f"{name}.app/Contents/Info.plist")
    path.parent.mkdir(parents=True)
    path.write_bytes(plistlib.dumps(info))
PYPLIST
Scripts/check-product-rules.sh --packaged-defaults Release.app
Scripts/check-product-rules.sh --packaged-defaults Development.app
for bundle in ReleaseWithoutAutomaticUpdates ReleaseWithIntegerFlag DevelopmentWithAutomaticUpdates DevelopmentWithWrongCheckDefault; do
    rejects Scripts/check-product-rules.sh 'Packaged defaults differ' --packaged-defaults "$bundle.app"
done

ui=Sources/PacemarkApp/UI
cat > "$ui/Ledger/LedgerSectionView.swift" <<'SWIFT'
// ProviderLogoView and provider cards are allowed inside the Ledger.
ProviderLogoView(providerID: .codex)
let expandAccountsHorizontally = true
SWIFT
cat > "$ui/Settings/GeneralPane.swift" <<'SWIFT'
func save() {
    store.setMeterLabel("Work", for: row)
}
SWIFT
printf 'user-name-write\t%s\t%s\t%s\n' "$ui/Settings/GeneralPane.swift" \
    'store.setMeterLabel("Work", for: row)' 'User commits the label.' > Scripts/product-lints-allowlist.txt
Scripts/check-product-lints.sh

cat >> "$ui/Ledger/LedgerSectionView.swift" <<'SWIFT'
@State private var collapsedRows: Set<AccountKey> = []
PDSDisclosureGroup(title, isExpanded: $isExpanded) { readings }
SWIFT
printf 'ProviderLogoView(providerID: .codex)\n' > "$ui/PopoverView.swift"
printf 'Image("provider-logo")\n' > "$ui/Settings/Panes.swift"
cat > "$ui/Settings/Disallowed.swift" <<'SWIFT'
selection.items[index].label
    = "CLI"
decisions.labels[id] = "Local"
decisions.menuBarBadges[id] = "CLI"
store.renameAccount(id, to: "Main")
SWIFT
rejects Scripts/check-product-lints.sh 'popover-disclosure: @State private var collapsedRows'
grep -F 'popover-disclosure: PDSDisclosureGroup' errors
grep -F 'PopoverView.swift:1: shell-mark: ProviderLogoView' errors
grep -F 'Panes.swift:1: shell-mark: Image' errors
grep -F 'Disallowed.swift:1: user-name-write: selection.items[index].label' errors
grep -F 'Disallowed.swift:3: user-name-write: decisions.labels' errors
grep -F 'Disallowed.swift:4: user-name-write: decisions.menuBarBadges' errors
grep -F 'Disallowed.swift:5: user-name-write: store.renameAccount' errors
printf 'store.setMeterLabel("Work", for: row)\n' >> "$ui/Settings/GeneralPane.swift"
rejects Scripts/check-product-lints.sh 'GeneralPane.swift:4: user-name-write'
