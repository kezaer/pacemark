# Pacemark UI work with a local model

Pacemark is a macOS menu bar app written in Swift 6 and SwiftUI.
The menu bar and popover show subscription usage and reset times.
Settings › Accounts manages which provider logins appear.

## Build and replay

With Xcode 27 selected, run `swift build` and `Scripts/check-test-preferences.sh swift test`. For hosted Mac app tests, run `Scripts/build-app.sh --deps-only` and `Scripts/test-mac-app.sh`. Unit tests use `DemoMemoryDefaults`. Integration tests that exercise plist persistence use a fixed suite from `PersistentDefaultsFixture`, which resets the domain before the test and removes the domain and plist after it.

Use a built-in demo such as `swift run Pacemark --demo single-account` for fixture data. Captured replay reads a local developer capture and keeps account edits in memory. Use `swift run Pacemark --demo captured` after creating a capture with the app's `--capture-demo` option. Keep real captures out of the repository.

## Find the UI

The popover and menu bar label live in [the Mac UI directory](../../Sources/PacemarkApp/UI). The [Settings panes](../../Sources/PacemarkApp/UI/Settings) bind to preferences through UsageStore. Read the [design guide](../../DESIGN.md) for tokens and layout rules.

## Live-window QA

From the checkout, run the light and dark fixture pass into a fresh directory.

```bash
./Scripts/build-app.sh debug
Scripts/qa/ui-pass.sh .build/qa-run-1
```

The guard reports all new Pacemark preference plists and QA display profiles, including when
capture fails. By default it fails on any new matching file in either directory. The `complete`
marker is written after capture, display teardown and the outer guard succeed.
For diagnostics on a shared Mac, set `PACEMARK_LEAK_GUARD_ATTRIBUTE=1` for SwiftPM, the
hosted app wrapper or the live pass, or use `--attribute swift|mac|qa` with the guard.
This mode reports every addition and fails on additions matching that run's known fixture
names. CI always enforces the full inventory. On first use, macOS can register a root-owned
`Pacemark QA Fixture-<display UUID>.icc` in `/Library/ColorSync/Profiles/Displays`.
Hosts that need a second display for the scale change can also register one
`Pacemark QA Fixture Fallback-<display UUID>.icc`. The names and serials are
fixed, so later runs reuse those profiles. Each
invocation owns its fixture and display. The controller holds a per-user cache lock
through disconnect verification. Concurrent runs wait up to five minutes for
their turn. On exit or interrupt, the controller stops its fixture before releasing
the display. If the controller dies, its pipes close and the fixture and display
owner exit. The UI pass keeps its session log in the chosen output directory.

`Scripts/qa/display-smoke.sh --display-only` requests the fixed display twice in one
run, verifies that both requests return the same ID, and verifies disconnect on
exit. WindowServer chooses the position for this check. The default
`Scripts/qa/display-smoke.sh` runs Ledger rhythm on a placed display. When its macOS
runner cannot create a virtual display, CI reports the graphical smoke check as skipped.

Wrap ad-hoc probes with `Scripts/check-test-preferences.sh <command>` and use in-memory
defaults for synthetic settings. `Scripts/clean-test-preferences.sh --count` inventories
known historical test plists. A developer can use `--delete` to remove those matches.

For the five pace states and their Settings previews, run
`Scripts/qa/ui-pass.sh .build/qa-pace-states --pace-states`. The menu bar capture uses the
production status artwork in an inactive fixture panel because the virtual display has no system
menu bar. The pace pass adjusts the Pace sliders through Accessibility and captures the
default 10/20 and custom 3/8 examples. It also captures both Increase Contrast appearances
and a limit-reached sentence beside a critical pace meter. Increase Contrast uses a fixture override available in
debug builds. Headless checks use `--render-popover <dir> --render-scenario pace-states` and
`--render-menubar <dir> --render-scenario pace-states`.

Run `Scripts/qa/ui-pass.sh .build/qa-pace-tolerance --pace-tolerance` for linked and separate
pace settings in both appearances. The pass captures the `pace-sides` fixture in Pace,
the popover and the status item. Accessibility drives the link switch, one-point adjustment,
both slider crossovers, and the reset buttons.

Omit `--pane` from a fixture launch to capture the General opening pane. Use
`--pane menuBar` to verify that a deep link opens Menu bar directly and that Style shows
Base selected for Icon size in a fresh defaults domain. Use `--status-item` to capture
the production status artwork at that size.

### Menu bar overflow

Run the overflow pass after assembling the debug bundle.

```bash
Scripts/qa/ui-pass.sh .build/qa/menu-bar-overflow --menu-bar-overflow
```

The virtual display has no system menu bar, so an inactive fixture panel runs the production
label and overflow controller with 13 labeled demo meters, including a dotted meter for a
signed-out X Subscription account. The pass checks the sign-in announcement in the full and compact
accessibility labels. Accessibility actions hide the full strip with room for the compact meter,
then hide the compact meter, then restore room for the full strip. The pass captures each
appearance, checks that the restored artwork matches the original
width and accessibility reading, and measures that **Show Fewer Meters** scrolls to the table.
The Settings copy and the shortcut clear when the full strip returns.

For a packaged app, SwiftUI does not expose its `NSStatusItem`. Pacemark finds borderless
status-level windows through AppKit and tests each one against the trailing menu-bar region
on its own display. A visible copy keeps the shared strip reachable, and the placed copy with
the most room governs expansion. Missing frames are unknown, and display and Space changes
allow time for windows to settle. The controller accepts an exact fit at the retry deadline and preserves that deadline across app activations. An increase of at least eight points since the last expansion can shorten the wait.

On macOS 27.2.1, a standalone native probe first placed a 56-point window at x = 1017 on the
right side of the notch. A refused expansion reported a 516-point window at the same x,
fully inside the 1800-point display, while the system menu bar host stopped exposing the
button. AppKit continued to report an ordered window and the same occlusion state. Pacemark
starts with the compact artwork on macOS 27 to measure a placed anchor and detects larger
frames that grow from a frozen leading edge. Activation, Space, wake, display and window
notifications only measure placement. Without Accessibility access, a silent placement
loss can trigger a speculative compact check on an idle poll after 45 minutes. Successive
healthy checks extend the interval to 90 minutes and then two hours. Speculation waits for
native popovers and menus to close and for two minutes of quiet after status item interaction.
Reopening Pacemark requests a check immediately when the item’s UI is closed. Verified
placement loss still switches to the compact meter promptly. An inconclusive check releases
the compact artwork after about three seconds. The Settings warning and special reopen
route require evidence of refusal.

When Accessibility access is already enabled, the monitor uses MenuBarAgent’s hosted button
bounds, including when the AppKit proxy is parked. Incomplete host reads, including children-read
timeouts on elements with leaf roles, are unknown. Pacemark
makes no permission request. The untrusted probe could read its own application menu but could
not read its own status extras or the agent. Core Graphics reported no local status-window
entries on this OS.
[Apple documents that `NSStatusItem.isVisible` stays true when the item runs out of
space](https://developer.apple.com/documentation/appkit/nsstatusitem/isvisible).

On the signed debug build, this command exercises the native bar with in-memory demo
selections. It starts with 26 labeled meters and reduces the selection to four after
15 seconds, so the chosen strip can be restored without switching foreground applications.
Eight seconds later it invokes the same placement recheck as reopen while keeping all four
meters selected and leaving Settings closed.

```bash
Scripts/pacemark.sh quit
open -g /Applications/Pacemark.app --args --demo multi-20 --qa-menu-bar-overflow
```

With T3 Code frontmost on the built-in display, MenuBarAgent reported a 51 × 30 pt compact
status extra and then the restored 153 × 41 pt strip. The six zero-size elements returned by
System Events’ first menu bar are the inactive application menus. Pacemark’s status extra
is in the separate `AXExtrasMenuBar` attribute. On macOS 15, native placement and restoration
still need physical verification. Regression tests inject an unchanged stale AppKit frame and
verify that the compact recheck discovers the newly limited room. If the system hides even the compact
meter, reopen Pacemark from Spotlight or Finder to reach Menu Bar settings temporarily.

### Usage history and `--replay-pace`

The shared usage history records only from `UsageStore.merge` on a fresh live reading, for live
windows with a known length, under the owner token of the login the row's default-login slot is
bound to (OpenCode and Antigravity under the row's hashed key). It is written at most once a
minute, on sleep and on quit. The recorder keeps at most two cycles per window. Demo, render, bench,
replay and XCTest-host launches keep no history.

`swift run Pacemark --replay-pace <scenario>` prints the pace coach's decision timeline for a
synthetic scenario (`--replay-pace` alone lists them). Scenarios run through a real store merge,
the default-login ownership, the history recorder and the pace coach with in-memory state; each
banner the coach would post is printed as a `BANNER` line, and `banners posted: N` ends the run.
The replay uses in-memory history.

Open Settings › Notifications and choose **Show Examples** to play every callout once. Open a
bundled demo with `--demo <scenario> --demo-callouts` to loop the same sequence under its native
menu-bar item. For the virtual-display QA fixture, `--reminders-expanded` opens the reminder
disclosure. The default rules are 3 days at 50% remaining, 1 day at 25%, and 6 hours at 25%.

Run `Scripts/qa/ui-pass.sh .build/qa-callouts --callouts` to capture a Claude Weekly warning with
custom pace colours in light and dark, a Codex banked reset, a Claude sign-out, and the
Notifications pane and its first three examples, including Under pace. The fixture places production meter artwork and the real nonactivating callout on the virtual display. The pass checks the caret
target, the spoken reading and dismissal through accessibility. The `--callout` launch option
also offers `queued`, `fallback` and `reference` for manual comparison. The native MenuBarExtra,
notch, Spaces and screen lock need a live desktop to verify the system integration.
Set `PACEMARK_QA_SOURCE_APP="$PWD/Pacemark Demo.app"` to stage the demo build as the separate QA fixture.

To try the callouts on the actual menu bar, build and open the separate demo bundle:

```bash
Scripts/build-app.sh demo
open -n -g "$PWD/Pacemark Demo.app" --args --demo menubar --demo-callouts
```

The demo loops through the same shipped alert examples as **Show Examples**. Each
appears for three seconds and points to a matching meter when one is available, or
to the center of the menu-bar item. Other built-in demos can use the flag too.
The bundle has its own identifier so it can sit beside an installed Pacemark. It
requires explicit built-in demo arguments and uses in-memory preferences and
accounts with fixture usage and spend providers.

Append `--demo-callouts-in-settings` to open Notifications in the native Settings
window and play the examples once. If a menu-bar manager hides apps launched from
the checkout, stage the demo under a separate directory in `/Applications` and
open that copy. Use Console's `com.kezaer.pacemark` subsystem and `callout`
category with debug messages enabled to inspect placement, session and queue gates.

On macOS 27, callouts using a remote status item require both a WindowServer menu-bar
window on the display and confirmation that its active desktop Space has fully
revealed the bar. A notched display can keep the menu-bar window and the top inset
while the bar is hidden. Pacemark loads the read-only SkyLight Space and reveal
queries at runtime. Remote callouts wait for a confirmed anchor, and the reading
timer runs only while the panel is on screen.

Open the resulting `index.html` to inspect the captured windows. For ad-hoc poses,
launch a shell inside one controller scope and run the fixture commands there.

```bash
Scripts/check-test-preferences.sh --allow-qa-profile Scripts/qa/pacemark-qa run -- bash
qa=Scripts/qa/pacemark-qa
"$qa" display up
"$qa" launch --scenario multi-20 --appearance dark --popover --long-lists scroll
"$qa" ax tree --window popover
"$qa" ax scroll popover.cards bottom
"$qa" shot .build/popover.png --window popover
"$qa" launch --scenario single-account --appearance light --pane general
"$qa" ax select-pane appearance
"$qa" ax tree --window settings
"$qa" ax press <identifier-or-title>
"$qa" ax set <identifier> <value>
"$qa" shot .build/display.png
exit
```

Run `Scripts/qa/ui-pass.sh <output-directory> --popover-footer` to capture and measure the card viewport, pinned footer, 40 pt Refresh and Settings hit areas, and Codex banked-reset column in light and dark. The pass covers Ledger, Standard and Compact at their natural heights and in a 180 pt fixture window, with a live reading and with a Codex setup card. It presses Settings through Accessibility and checks that the popover closes. Each layout is also captured mid-refresh, with Vision checking that the footer shows progress. Use `pacemark-qa launch --popover --short-popover` with a demo scenario to reproduce the short window.

Drag a single-account Ledger card from the header, body or limit rows. On multi-account cards, the header, padding and spaces between account blocks move the provider. A drag from an account block moves its name, chips and limits. Check buttons and menus by clicking and by attempting to drag from them. Verify that only the target lifts and the footer and popover frame stay in place. Exercise Escape and a release outside the permitted drop area.

Launch `--scenario ledger-groups --popover --provider-reorder --labels accounts` for the Codex 100 and 200 rows. Use `mouse down`, `mouse drag`, and `mouse up` with x and y in points from the popover's top left. The fixture dispatches events inside its own window. Add `--reduce-motion` to check the gesture with movement animations off. Relaunch with `--status-item --provider-reorder --labels accounts` in the same session to compare the strip and its accessibility label using the saved order. The display session removes its temporary preferences on teardown.

With the demo bundle built, run `Scripts/check-test-preferences.sh --allow-qa-profile Scripts/qa/pacemark-qa run -- python3 -B Scripts/qa/account-reorder.py .build/qa/account-reorder` to capture a single-account card lifted from its body, a Claude account block lifted from a limit row, and a Codex account reorder with the matching strip. The captures use one dark 2× display session.

For cursor QA, launch `--scenario ledger-reorder --popover --provider-reorder --ledger-geometry --use-reset`.
Use `check --window popover` for card and control frames, `mouse move x y` to send a fixture hover,
and `mouse cursor` to record the fixture's current AppKit cursor in its session log. Set
`PACEMARK_QA_PASS_LOG` to a fresh absolute path before `pacemark-qa run` to save the fixture log.
Check the header, details, read-only chips and padding for the open hand. The whole block moves from a detail on a multi-account card. The whole card moves from a detail on a single-account card.
Check the banked reset button and recovery controls for the arrow. After moving at least 4 pt
with the button held, check for the closed hand over the footer. Check again after `key escape`,
an in-list drop, and a drop outside the card viewport. Fixture input leaves the system pointer in place.

With the demo bundle built, validate hover help for the enabled Codex reset button and the
countdown in single- and multi-account cards. The pass moves the fixture pointer, checks the
tip window and reads its rendered text in light and dark.

```bash
PACEMARK_QA_SOURCE_APP="$PWD/Pacemark Demo.app" Scripts/check-test-preferences.sh --allow-qa-profile \
  Scripts/qa/pacemark-qa run -- python3 -B Scripts/qa/ledger-hover-tips.py .build/qa/ledger-hover-tips
```

Run `Scripts/qa/ui-pass.sh <output-directory> --banked-connected` to measure rendered account names, banked-reset gaps, and remembered status alignment in both appearances. The 363 pt Codex card exercises Connected badges beside names and banked resets, including rows where the badge yields to the name.

The `ledger-chip-centering` scenario includes an X Subscription account on the Free plan, Codex Pro Lite and a banked reset, Antigravity’s stale badge, and a grouped Claude account. Add `--ledger-geometry` at launch to expose the rendered name and chip boxes individually in `check --window popover`. To capture at 1x, set `PACEMARK_QA_DISPLAY_SCALE=1` before connecting the virtual display and pass `--scale 1` to `Scripts/qa/ledger-geometry.py`.

Run `Scripts/qa/ui-pass.sh <output-directory> --t3-codex-homes` to rescan and capture the T3 Code · Codex sheet in both appearances. The fixture has two Codex homes with empty sign-in marker files, including a disabled instance, and one signed-out home. The pass checks that the signed-out home is available in the sheet and absent from the popover and its sign-in count.

Run `Scripts/qa/ui-pass.sh <output-directory> --use-reset` to capture the Codex reset chip,
confirmation, spinner, and inline error in light and dark. The fixture uses a fake consume
result and measures the chip column through each state. It also captures T3 Code and CLI folder
confirmations and checks that the wrapped folder copy and both buttons fit inside the confirmation.

Use a built-in demo scenario or `single-account`. The launch command accepts `--long-lists columns|scroll` and `--meter-style micro.chip.event` (or another supported meter token). Each launch replaces this session's previous QA window. The controller copies the built app to a separately identified fixture bundle, runs it with in-memory defaults, and places a nonactivating panel on a 1512 × 982 point virtual display. The display uses private CoreGraphics classes and requires a logged-in graphical session.

Add `--minimum-settings-size` to capture a Settings fixture at its minimum content size of 720 × 600 pt.

Run `Scripts/qa/ui-pass.sh <output-directory> --accounts-layout` to check Accounts and the
Codex Add Source sheet. At 800 and 720 pt in light and dark, the real-shape fixture
exercises long names, addresses, and paths, both merged source buttons, and account
status examples. The pass scrolls through the pane and checks each visible label
against its own Accessibility frame and cell bounds. The same reports retain the
usual overlap, inset, and truncation checks.

AX commands require Accessibility permission. Capture requires Screen Recording permission. The helper checks each permission without prompting and prints the responsible process name and path on denial. In System Settings → Privacy & Security, grant the indicated permission to that host. The pass records missing permissions in the contact sheet and exits unsuccessfully if captures remain outstanding.

The pinned popover uses the app's own shell. Final acceptance of the system MenuBarExtra glass requires a human look.

For the Settings sidebar header, run `Scripts/qa/ui-pass.sh .build/qa-logo-sidebar --logo-sidebar`.
The short pass and the default matrix both check the painted icon center and text leading edges
against the General row to within 0.5 pt in each appearance. For the empty menu-bar mark at 1×
and 2×, run `Scripts/check-test-preferences.sh swift run Pacemark --demo single-account --render-menubar .build/qa-logo-sidebar --render-empty-meters`.

Run `Scripts/qa/ui-pass.sh <directory> --always-open` for the Ledger and its window visibility settings.
The `popover-windows` fixture contains Claude's three windows, two Codex accounts and Antigravity's
two Gemini windows. The pass captures Fable hidden, all Claude windows hidden, and the only
window on the first Codex account hidden. Reproduce those states with `--popover-hidden-windows fable`,
`claude`, or `codex-main`. Pass `--minimum-popover-height` with `launch --popover` to constrain the
fixture to 300 pt and verify that the list scrolls beneath the pinned chrome.

Each capture has a JSON layout report linked by its image stem (`.check.json`).
Run `Scripts/qa/ui-pass.sh <output-dir> --pace-colors` to capture the Pace tolerance
controls, reset colors, popover, Menu Bar settings, and production menu-bar artwork with the
`pace-colors` fixture. Set `PACEMARK_QA_BASELINE_DIR` to compare with a different
baseline directory.
For the stale reading tooltip, launch the `multi-mixed` scenario with `--popover
--tip-prefix 'Stale reading'`. The fixture pins the tooltip on the older Codex Work row.
Capture the popover in both appearances without moving the pointer.

The comparison uses ImageMagick, blurs both captures by one pixel, and counts pixels
whose grayscale difference exceeds 4%. The contact sheet flags every nonzero score.
After reviewing a complete pass, run `Scripts/qa/baseline.sh approve <run-dir>`
to store its reference images under `~/Library/Application Support/Pacemark/QA/baseline/`.
Hand off the build only when measured checks pass, every changed capture is explained
in the round's change list or fixed, and independent visual review has no high or medium findings.

The acceptance matrix covers all ten Settings panes and the popover.

The fixture keeps Settings inactive and uses a nonactivating solid window behind
the captured panel on its virtual display. The app and its demo data use a pinned
clock. The layout report measures a 12pt horizontal card inset, 8pt divider
clearance, row-padding and column-edge differences up to 1pt, intersecting
controls, and misplaced dividers. It checks visible text ranges where AX supplies
them. With a capture supplied via `check --image <png>`, disabled AX text is
sampled for a minimum 3:1 luminance contrast. Capture geometry is in points.

Each report retains the capture-relative accessibility tree and per-rule measurements.
The checker aligns trailing controls to within 1pt (B7). It samples rendered glyphs against
their local background in labelled controls and uses Vision word rectangles to separate text
inside combined accessibility elements (B8). The floor is 4.5:1 for enabled text and links,
and 3:1 for disabled labels and checkbox outlines. Headers need at least 8pt above and below
their content, with at most 1pt difference (B9). Rows of one kind can differ in height by up
to 1pt (B10), adjacent table columns require at least 8pt of clearance (B11), and the sidebar
identity-to-first-row gap is 12pt with 1pt tolerance (B12). The matrix includes menu labels,
enabled Warm-up, and a dark API Spend capture on a midgrey substrate.

## Real setup shapes

`RealShapeFixture` builds a fresh synthetic home tree shared by Swift tests, the virtual `--real-shape` pass, and the main-display live smoke. The virtual pass captures the Codex popover and Accounts pane in both appearances.

```sh
Scripts/build-app.sh debug
Scripts/qa/ui-pass.sh .build/qa/real-shape --real-shape
```

The same fixture covers the default CLI merged into T3 **100**, T3 **200** switched off,
unsigned **Local**, an owned login, and an attached folder. The virtual pass also
opens merged source details and Add Source, then exercises adding a signed-out login.

To refresh the fixture's structure, inspect only the T3 settings JSON with the account owner's authorization. Record the field names, value types, presence of optional fields, driver kinds, and enabled or disabled flags. Retype the shape using invented instance IDs, names, and fixture-relative directories. Use an empty sign-in marker for each synthetic signed-in T3 home. Keep real paths, identifiers, names, emails, environment values and settings dumps out of the repository and evidence. Do not open any auth, token or session files. Use synthetic usage, reset times and credit counts for the Codex readings.

Run `Scripts/qa/live-smoke.sh` for the native status item and callout checks. See [the release guide](../RELEASING.md#verification-tiers) for the main-screen prerequisites and evidence.

## Rendered spacing and fit

Run the fixture manifest on an unlocked macOS session with Accessibility and
Screen Recording access for the responsible host. Both scales use the same
virtual monitor identity. The helper selects the backing mode and verifies the
window bounds, capture scale and PNG dimensions. ScreenCaptureKit composites the
fixture process’s windows, including its backdrop, on the QA display.

```sh
Scripts/qa/rendered-matrix.sh .build/qa/spacing
Scripts/qa/rendered-matrix.sh .build/qa/spacing-smoke --profile smoke --live-only --live-budget 720
Scripts/qa/rendered-matrix.sh .build/qa/spacing-focus --appearance light \
  --pose ledger-name-only --pose 'settings-menuBar-720-normal-top'
```

Choose a fresh output directory for each run. The manifest assigns a pose to
each window, appearance, width and interaction. Each pose launches a fresh app
on the same display. The controller switches backing scale in place when
WindowServer supports it and otherwise allows a single connection per scale.
Per-scale results list missing poses, elapsed times and shared display teardown.
The run report counts creations by starting scale. A capture request has 20 seconds to
return and the entire pose has 45 seconds, including measurement. A timeout
fails the run and records the affected pose and remaining work. Each PNG has capture metadata, the AX tree
and a layout report. The report gives hit areas in points, text paint bounds,
Core Text advance, rendered mode and reveal policy. Named fit rules require a
complete Vision match or matching glyph coverage. An AX string alone cannot
pass. Named optical rules derive cap tops and baselines from the sampled ink and
the shaped glyph bounds. Like edges get one device pixel of tolerance. The
popover width probes straddle the shipped fixed panel widths and expose clipping
at those edges. Settings width probes resize the layout host. At 2×, the
fixture keeps the exact half-point width in the hosting view and crops the
capture to it when AppKit rounds the outer panel up.

Pull-request CI and `Scripts/ci-local.sh` run the 21 smoke poses in both
appearances at both scales with a 12-minute live budget. The **Full rendered
layout** workflow runs daily and on demand. It runs the full manifest in four
scale-and-appearance jobs. The default local command still runs the full matrix.

A run with exit 77 records an infrastructure result. Complete live capture on a
graphical worker when the hosted runner cannot use its display. CI runs the full
offscreen status raster suite separately with `--raster-only`. The hosted test
wrapper also checks that AppKit and SwiftUI layout tests both see the injected
1× scale while their windows stay offscreen.

`Scripts/check-layout-literals.sh --report` counts raw dimensions, including
local aliases, and audits the counted platform and artwork exceptions. After
the layout migrations have cleared the report, change the workflow step to
`--enforce`. This fails on new literals and unused allowances. Run
`Scripts/check-layout-literals.sh --self-test` to test the lexer.
