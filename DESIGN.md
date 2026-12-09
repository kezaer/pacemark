# Pacemark Design System

Product logic lives in [BEHAVIOR.md](BEHAVIOR.md).

Read before adding or changing UI. The tokens live in code, and the comments beside each one
hold its rationale (anchors like `R2C19`, `PA11b`). This file is the index: where each token
lives, which component does which job, and the rules for extending them.

## Mac Settings and popover

The shared SwiftUI components live in `Sources/PacemarkSharedUI/DesignSystem/PDS.swift`.
Use `Space` (4, 8, 12, 16 and 24 pt), `Radius`, `Typography`, `Ink` and `Metrics`.
Pane titles use 20 pt semibold, rows use 13 pt, and help uses 11 pt.
Section and column labels use 11 pt semibold in sentence case with default tracking.
Numbers that update in place or sit in a column
(percentages, counts, countdowns, ages, money, clocks) use tabular figures through the
`Typography.number`, `numberLarge`, `numberSmall` and `chipNumber` tokens; AppKit text uses
`NSFont.monospacedDigitSystemFont`. Names and prose stay proportional; only the clock run of a
waiting status is tabular. `Typography.code` (10.5 pt monospaced) sets commands and paths.
Units follow where they appear:
  - Readings (countdowns, ages, clocks, menu-bar callouts) are compact: "4h 59m", "2d 5h",
    "2m ago", "just now", "Waiting · 2:05", then "1h 5m" past an hour.
  - Picker values use short words: "5 min", "1 hour".
  - Units inside full sentences are spelled out, with no-break spaces
    (`Countdown.spelledDuration`): "every 5 minutes", "runs out in about 1 day 22 hours".
  - VoiceOver hears readings in words (`Countdown.spokenAge`, "2 minutes ago";
    "Waiting, 2 minutes 5 seconds"). Account rows are 28 pt tall. Settings panes
start 24 pt from the top and separate tiles by 16 pt. Both surfaces share the
glass and native material selection in `PDSSurface`. The popover and Settings surfaces use no background glow. Card headers centre marks, titles and small controls between the top edge and divider. Centre row content between its boundaries. The Mac host supplies the existing tuning and accessibility overrides.

Open each Settings pane with its title and put instructions beside the controls they explain.
Section headers contain a title and may have a read-only caption. Provider headers omit count chips. Account rows can show plan and banked-reset chips. Leave out the reading column labels when a card has no reading. Keep the vertical rule that groups an account's limits.
Avoid repeating the first row label in its section header. Place a single setting in its related tile as a normal row. Place interactive controls in content rows. Accounts provider cards keep the provider switch and Add Source action together in their header because both apply to the whole provider.
Use sentence punctuation in status copy and leave unavailable table values blank. UI strings contain no em dashes.

`PDSCard` and `PDSSectionHeader` define section chrome. `PDSRow`, `PDSPickerRow`
and `PDSToggleRow` centre controls and share a divider. `PDSColumns` aligns
text to the leading edge and tabular numbers to the trailing edge. A menu column
has a fixed width, a leading truncated value and a trailing chevron. Its header
uses the same width. Use `PDSChip` for metadata, `PDSHelpText` for explanations,
`PDSStatusLine` for action results and errors, `PDSHoverTip` for delayed panel help,
and `PDSSidebarRow` for navigation.

`PDSCheckboxCell` centers a native checkbox with a named accessibility label in a
table column. `PDSEmptyState` places one sentence and an optional action in a
standard row. Style its action with `SetupChipButtonStyle(size: .small)`.
`PDSSheetFooter` places Back and Rescan on the leading edge and Cancel and the
commit action on the trailing edge. The sheet supplies each button’s keyboard
shortcut and disabled state.

Run `swift run Pacemark --render-design-system <directory>` for both gallery sheets.
`Scripts/check-design-system.sh` checks Mac UI, the first-launch import notice,
and shared views in CI. Both design-system allowlists record an occurrence count
and a reason for each exception. The check fails when the source adds or removes
an occurrence. Computed help copy is audited at its call site because it can
carry errors from another layer.
Add a token when an existing role cannot express a need shared by multiple views.

## Rules

1. **Use a token or say why not.** Before writing a literal size, gap, radius, colour, or
   curve, look for it in the tables below. If a one-off literal is genuinely right, give it a
   one-line WHY comment. A bare magic number is a review finding.
2. **A new token needs a second call site.** A value used in one place stays a commented local
   constant. Once a second site needs it, promote it into the surface's `…Metrics`/`…Style`
   enum. If a Settings pane also needs it, move it to Core
   (`PacemarkColorValues`, `PacemarkBrandRamp`).
3. **Colours are WCAG-checked and scheme-paired.** Every ink/fill token takes `dark:` or
   `scheme:`. Don't use `.secondary`/`.tertiary` for text on cards; use
   `ProviderStyle.secondaryText`/`tertiaryText` (system tertiary measures ~2.3:1 on a dark tile).
   Brand values are OKLCH stops, and contrast is asserted in `BrandColorValuesTests`.
4. **One meaning per colour.** The Ledger and menu bar compare displayed remaining quota
   with the pace tick for live windows with a known future reset and duration. Either
   direction uses neutral label ink within 7 percentage points, orange up to 15 points,
   and red beyond 15 points by default. The neutral fill is near-black on light
   surfaces and near-white on dark surfaces, with stronger Increase Contrast variants.
   Settings › Pace links both sides initially. Turning off
   Same on both sides shows separate inclusive limits and colors for Below pace and
   Above pace. Each group has On pace, Off pace, and Far off pace wells in that order.
   The diagram clears both sides of its midpoint mark to the card so the mark stays visible across all swatches.
   A reading exactly on the mark
   uses the Below pace on-pace color. Linking uses the Below pace choices for both sides
   and restores the saved Above pace choices when the user unlinks them.
   Neutral resolves against the status item's effective appearance, the preview's Light bar
   or Dark bar setting, or the local appearance for the Ledger and color wells. Custom
   colors use the same sRGB swatch in both appearances.
   Restoring the colors brings back the appearance-specific palette and links the sides.
   A custom fill keeps its chosen color. Pace numerals use the normal text ink when a
   custom color has insufficient contrast for small text.
   Without pace evidence, meters above 50% left use the Below pace on-pace swatch.
   Orange means above 15% through 50% left and red means 15% or less. Both dark critical fills have accepted contrast
   exceptions on the neutral track and Ledger card. The numeral has its own contrast-checked ink.
   Account and lifecycle states use neutral ink. Provider refusals, limit-reached sentences
   and spend alerts retain their separate critical status ink.
5. **Things that look the same behave the same.** A filled, outlined chip is *state*; a flat
   pill is a *metadata label* (`IdentityCapsuleStyle`). Text buttons have a resting container.
   Bare glyph buttons belong in toolbar and title rows.
6. **Motion only from `PacemarkMotion`**. Never declare
   your own curve, duration, or spring in a view. No pulsing, breathing, or looping
   attention animations. The footer’s Refresh symbol rotates only during active work and respects Reduce Motion. The loading drip also reflects live state: one falling
   drop per 1.8s while waiting on the user, with a 0.45s fall and 0.6s ripple; no scale or
   opacity pulse. Slosh, end hold and drain durations live in
   `PacemarkCore/Models/LoadingMotion.swift` (loading-language KTD21).
7. **Provider parity** (AGENTS.md): styling reaches Claude, ChatGPT, X Subscription, Google AI Ultra, Copilot, and OpenCode alike.
   Per-provider values go through `ProviderStyle`. The X Subscription card uses the X logo
   for both CLI sources and every plan. The ChatGPT card keeps the OpenAI mark. The Google AI Ultra
   card uses the four-colour Gemini mark, drawn as a silhouette in the menu bar. Never special-case
   one provider's look inline.
8. **Chrome is restrained and layered.** Low-alpha fill + faint ring + 1pt inset lip + 1pt
   shadow. Never a bright rim (keep it ≤ ~0.15 white in dark). Content tiles are never a
   second `.glassEffect` (glass is only for the shell and controls).

9. **Use Core account health.** Build account status from the display snapshot and
   `AccountHealth`. Derive `ReadingHealth` from the snapshot and remembered state.
   Use reading health for quota, pace, and sign-out callouts. Setup, removal and
   discovery affect status copy and recovery controls. The Ledger row, section and
   footer use the same `LedgerAccountPresentation` for stale and setup indicators.
   Settings and the menu bar share the Ledger’s value ink and reset/read-age cell.
   `check-design-system.sh` rejects UI branching on raw account `Freshness` or
   `FailureReason`. Per-window provenance still controls individual quota readings.

## Settings and ledger alignment

- A form row includes its title, optional help and trailing control. Center the control on the entire row and use 8 pt of padding above and below its content. Place dividers between complete rows.
- Use a bordered native pop-up for form choices. Reserve the borderless menu and chevron for dense table cells. Use the PDS scheme-specific link ink on translucent cards.
- Use `PDSCheckboxPopover` for multiple choices behind a summary button. Save each change as it is made and keep the checklist open for the next choice.
- In Settings tables, align account names with their provider heading text, inset past the provider mark. Align numeric headings with the trailing edge of their values. Leave 12 pt between adjacent reading headers and truncate long headings at the tail. The Menu Bar table reserves room for an account name such as “Claude account 1” at both widths and uses the 8 pt column gap. At the standard width, it also reserves room for a short plan chip and keeps the compact Label editor inline on the 40 pt meter row. The narrow layout puts the wider editor below the account. Long names use the longest prefix that fits and reveal the full name on hover and to VoiceOver.
- In Expiring Resets, use the shared Settings table with **Account**, **Expires** and **In** headings. Repeat the account name on each expiry row. Right-align the local date and time and the countdown in fixed 144 pt and 72 pt columns with a 12 pt gap. Use one hairline between account groups and keep the rows within each group together without dividers. Put the muted last-read age below the first account name when the inventory is stale. Availability text spans both time columns.
- In the Ledger, account names start at the card header mark's painted leading edge, at one weight and full ink, stale accounts included. One visible quota sits on the name line. Put its accompanying status and recovery actions on a help line below the name, aligned to its leading edge. With all quotas hidden, show “Limit hidden” or “Limits hidden” on the name line and keep any accompanying status below it.
- A single-account Ledger card can be dragged from any part of its surface. On a multi-account card, an account's whole block, including its limit rows and read-only chips, moves together. The header, padding and space between account blocks move the card. Buttons and menus show the arrow and respond to clicks. Drag regions show the open hand. The closed hand takes priority during a drag. The lifted card or block uses the same shadow, and its neighbors move with the reorder spring. With Reduce Motion they move immediately. A provider drop stays within the card list, and an account drop stays within its card. Escape or dropping outside cancels. VoiceOver offers Move Up and Move Down on provider groups in the Ledger and Accounts settings. Menu Bar uses the same provider and account order. Make Main selects the primary account and moves its row to the top.
- Two or more visible quotas each get a detail row. Put sentence-case labels (“5h”, “Weekly”, “Fable”) in secondary ink past the mark slot. Group the rows with a 1.5 pt rounded rule in separator ink at 55%. Centre the rule under a reference “M” of the name font and extend it 6.5 pt beyond the centres of the first and last labels. VoiceOver reads the name and then each limit in order. Leave one 8 pt gap between account groups, including accounts that occupy just the name line. Detail rows keep their 22 pt pitch.
- `LedgerAccountPresentation` decides quota placement for every provider. Count only the quotas visible in the popover after user settings and provider-specific filters. The row renderer and column planner both consume that presentation. `Scripts/check-design-system.sh` flags separate quota loops in the UI. The geometry tests and live-window QA cover inline and grouped rows.
- Quota cells and meters render `ResetPresentation` for countdowns, read ages, exact-time help, VoiceOver and numeric transitions. `Scripts/check-design-system.sh` flags direct reset formatting in views.
- A stale account keeps its last readings in muted ink, with their ages in place of reset countdowns. A reading without a timestamp leaves that cell blank. Transient failures show a Stale badge. Confirmed sign-out and reauthentication show “Signed out · showing last reading” beside the recovery action. Other recovery states keep their specific sentences. A card whose every account shows an age heads that column Read. The footer names up to two stale accounts ("Updated 1m ago · X Subscription stale", with the account name when the provider shows several) and falls back to a count ("3 stale") when more are stale or the names do not fit. Setup and sign-in status ("1 needs sign-in") replace the whole line.
- The Settings header mark fits the navigation glyph column. The title and version share the navigation labels' leading edge. Leave 12 pt between the header and list.
- Beside percentages use a font size equal to half the rendered ring diameter. Label size controls only the label band. Reserve at least 2 pt above and below labeled status-item artwork.
- Center pane specimens in a full-width Preview card. Summary tiles and their pickers share equal columns.

Popover window choices stay saved through partial readings and temporary account absences.
Each account keeps its 32 most recent hidden window choices.

A menu-bar strip reserves one shared label band whenever any meter has a label. Unlabelled gauges in that strip share the labelled gauge’s baseline.
Labels are only what the user typed: a blank label leaves the gauge unlabelled, and the
Settings field always prompts “Add label”. Pacemark never invents a caption.

Ledger provider cards have 6 pt of vertical clearance. Leave 8 pt before API Spend and between columns.
Ledger provider, setup and API Spend cards share the 12 pt PDS card inset on all sides.
Measure the top to the highest of the provider mark, heading cap rail and recovery control.
Every Ledger provider header uses the same 14 pt mark slot. Fit the artwork to the
provider's established optical height within that slot, preserving the artwork's aspect ratio.
Measure the bottom to the lowest final text baseline, chip, control or group rule.
Use the painted content rails for the sides.
Account names and provider marks start at the
painted leading rail. The inset follows the last row in each card fragment.
A signed-out account uses a dotted ring in its configured meter. The status item’s
accessibility label announces when an account needs sign-in.

Fresh Settings windows open on General unless the action specifies a pane. A standard
Settings action brings a visible window forward on its current pane. New menu-bar
configurations use Base for Icon size, and existing selections retain their saved size.

### Settings map

| Sidebar destination | Cards and controls in order |
| --- | --- |
| General | Open at login, then Updates with the automatic switches and Check for Updates |
| Accounts | Provider and account cards, then Background activity with Refresh every and effective CLI intervals |
| Menu Bar | Meter preview and reorderable Meters table, then Style with Icon size, percentage and label visibility. Advanced contains Label size, Show pace tick, Stroke width, Label weight and Logo scale. |
| Pace | Reading a meter, then Pace tolerance |
| Popover | Preview, Limits, Summary tiles, Account display |
| Notifications | Notification controls, scope and examples |
| Warm-Up | Consent and schedule, then provider tables |
| Expiring Resets | Automation controls, then the ChatGPT reset inventory |
| API Spend | Spending period, then provider key and spending cards |
| Agents | Access switch and address, Connect your agents, command-line tool |
| About | App details and feedback, then credits and license |

The popover starts with the scrollable card list at the shell’s top inset. Optional summary tiles scroll with the cards. The footer stays visible as the window shortens. It shows setup status in place of the freshness stamp while a card needs input.

The Ledger viewport sits 8 pt from the top and both sides of the shell in one and two columns. Leave 8 pt from the last card border to the footer action plates and 8 pt from the plates to the shell bottom. Centre each plate and icon on the status cap height. Align the footer text's leading ink with the provider marks and account names, and the power icon's trailing ink with the resets and read-age column. These rails sit 12 pt inside the card borders. Refresh, Settings and Quit have separate 40 pt hit areas with 4 pt between them in every layout.

Refresh shows activity and disables itself while a user refresh runs. The sliders button closes the popover and opens Settings on General, including when the window is already open. The popover handles ⌘, and ⌘R. When macOS limits the menu bar item, reopening Pacemark from Spotlight or Finder still takes users directly to Menu Bar settings.

The Ledger aligns the trailing edge of each banked-reset chip 12 pt before the pace bar. Reserve the status badge before fitting the full name and plan, and drop the plan first. Remembered rows share a status start, and rows without a chip can use that space for their identity.
Centre plan pills, status badges and banked resets on the name’s cap height within the fixed 20 pt name line. When that line ends a card, count any chip box that extends below the last text baseline. Detail and help lines keep their established pitch.

In Pace’s Reading a meter diagram, the three numbered callouts share a row above the artwork. The legend sits to the right, centred alongside the diagram.

### Spacing checks

Use `PDS.Space`, `PDS.Metrics`, or named surface dimensions such as `LedgerMetrics` for layout.
Use `.zero` when a view needs no gap. `Scripts/check-design-system.sh` rejects numeric literals
in stack and grid spacing, padding and edge insets, frame dimensions, and spacer minimum
lengths under `Sources/PacemarkApp/UI`. It also checks expressions that mix tokens and literals.
A justified exception belongs in [the spacing allowlist](Scripts/design-system-spacing-allowlist.txt)
with its file, argument, expression, occurrence count, and reason. Remove the entry when its last use goes away.

Ledger parents own the vertical gaps in `LedgerMetrics`. Headers, account rows, the summary and
the footer provide their own content heights. Their containers place them with the shared gaps.
The column planner provides the Ledger card bounds directly to the renderer, including the
height used to pin the footer. It adds the header and both optical insets once per
fragment. Account presentations budget the tallest element on the
name line. Two lines of 11 pt status text occupy 28 pt using the system font's rounded
line metrics. Small setup chips and compact glyph actions occupy 22 pt. Visible reset
feedback counts as a detail row.
The summary strip reserves two caption lines and contributes its fixed height and gap
to the viewport. The empty tile supplies its height on the first layout pass.
The 24 pt Ledger footer band follows the action plates. The 40 pt hit areas use
the surrounding 8 pt gaps. The shell's solid accessibility surface has no separator stroke.

The same demo on v1.2.0, v1.3.1 and d30edff measured 34, 33 and 33 pt from the header text
center to the first account text center. The footer text started 17 pt after the last card
in all three builds. The one-point difference followed the section label typography change
in #44. Removing the first row's extra top inset and the footer's top inset brings the
distances to 25 pt and 13 pt while keeping the established spacing between accounts and
40 pt footer action targets.

[`ledgerGeometrySnapshot`](Tests/PacemarkAppTests/PopoverColumnsSizingTests.swift) pins the design
dimensions in points. [Hosted Ledger geometry tests](Tests/PacemarkAppTests/LedgerHostedGeometryTests.swift)
compare rendered card frames with the planner in one and two columns, and check that each
status and action fits its row. The virtual-display Ledger snapshot walks each rendered card
and row in both appearances and records adjacent gaps through the footer. It measures from
the header cap top to the account name’s cap top and baseline, and checks each chip’s
centre against the name’s cap-height centre before writing a reference. Update both
expectations with an intentional geometry change. Run `Scripts/qa/ledger-rhythm.sh --record` on an unlocked QA
display session to update the 2x geometry tables. Repeated captures of the unchanged
single-provider panel differed by as much as 0.18% at an 8/255 channel threshold,
so the smoke compares geometry in points. The footer pass checks the painted Settings plate gaps
and the straight bottom edge at 1x and 2x in both appearances, including the solid surface.

## Where tokens live

All paths are under `Sources/`.

| Concern | Token home | Notes |
|---|---|---|
| Motion | `PacemarkSharedUI/PacemarkMotion.swift` | `settle` (house curve, 200ms), `quickSettle`, `pressDown` + `pressScale` 0.96, `hoverIn`/`hoverOut` (glyph pills), `rowHoverIn`/`rowHoverOut` (plain ease for full-width rows whose ink changes on hover), `valueSpring` (critically damped, never overshoots a value), `reorder`, `paneIn`/`paneOut`, `partIn`/`partOut`. Reduce Motion: wrap with `resolved(_:_:reduceMotion:)`, `fade`, `numericText`. AppKit event detection and window curve stay in `PacemarkApp/UI/PacemarkMotion+AppKit.swift`. |
| Brand & semantic colour | `PacemarkCore/Models/BrandColorValues.swift` | `PacemarkBrandColorValues`, `PacemarkBrandRamp` (OKLCH), `PacemarkColorValues` (text inks, hairlines, wells, fills), `PacemarkSeverityColorValues`. SwiftUI-free. |
| Colour call surface (shared by both apps) | `PacemarkSharedUI/ProviderStyle.swift` | `accent`, `textAccent`, `secondaryText`/`tertiaryText`, `accountTitleInk`, meter inks, `severityColor`/`severityFill`, `recessedWell`, CTA gradients, SVG mark per scheme. |
| Ledger shell | `LedgerMetrics` | Shell widths 384 and 750 pt. The 8 pt outer inset and 8 pt column gap yield one 368 pt card or two 363 pt cards. |
| Compatibility popover shell | `PopoverCardMetrics` (`PopoverView.swift`) | Shell widths 384 and 750 pt, margin 19 pt and column gap 20 pt. `cardsHeightCap` 640 is where one column becomes two, and where two columns scroll. With Scroll vertically, `verticalCardsHeightCap` scrolls at the screen's free height less `popoverChromeHeight`, at most 900 (a 300 guard covers a bad screen reading). The chrome budget covers footer, spacing and screen clearance. |
| Popover columns | Core `AccountColumnsPlanner` (`Models/AccountColumnsPlan.swift`) → `PopoverPlanModel` → `PopoverColumnsLayout` | Card pad 13, card gap 20, account gap 26 (Standard) or 4 (Compact). Never more than two columns. |
| Compact account row | `PacemarkApp/UI/CompactAccountRow.swift` (`CompactAccountRow`, `CompactCardHeader`), decided by Core `CompactAccountRowRecipe` | Approved 2026-10-13: row 26, rows 4 apart, title 13 semibold, cells 84 wide and 12 apart, cell numeral 15 semibold, no per-cell label. One `CompactCardHeader` per card (26pt: 11pt tertiary "5h left"/"wk used" right-aligned over each number column, the provider name over the account names, one hairline) repeats in each column a split card occupies. Meters draw as the Micro twin of the user's style. A Standard section among Compact rows sits 11pt further out each side. |
| Ledger account row and summary | `PacemarkApp/UI/Ledger/`: `LedgerMetrics`, `PopoverLedgerType`, `LedgerAccountRow`, `LedgerAccountPresentation`, `LedgerSummaryStrip`. Reading recipes in Core `LedgerRowRecipe` and `PopoverSummaryRecipe`. | 36pt rows with a 70pt pace bar and monospaced percentage and reset columns. Multiple visible quotas get 22pt detail rows and a grouping rule. A single visible quota shares the name line, with any status in its own 22pt help line. Settings › Popover uses a shared table with a checkbox per account window. Hiding every window keeps the account’s identity and status visible. Optional summaries use the shown windows and the same pace bar for quota. Pace numerals use `PDS.Ink` warning and critical tokens. Ledger sections use `PDSCard`. Fixed-height summary tiles share `PDSCardSurface`. |
| Provider card | `PacemarkApp/UI/ProviderCardView.swift`, `PacemarkSharedUI/IdentityRow.swift`, `PacemarkSharedUI/IdentityCapsule.swift` (`IdentityRowMetrics`) | Card: `.padding(13)` + `.raisedTile(cornerRadius: 10)`. Identity row: mark slot 15, gap 6, title 15 semibold / −0.15 kern, capsule height 18, capsule label 10.5 medium / +0.2 kern. |
| Capsules & chips | `PacemarkSharedUI/IdentityCapsule.swift`: `IdentityCapsuleStyle`, `.identityCapsule(fill:horizontalPadding:border:)` | Metadata fill 0.12, stale fill 0.18, state border 0.35 @ 1pt. |
| Setup cards | `SetupCardMetrics`, `ClaudeSetupStyle`, `CodexSetupStyle` | Gaps 6 / 12 / 20. Body 12.5, notes 11. The two provider enums stay decoupled by design; their numbers live in `PacemarkBrandRamp`. |
| Settings copy | `SettingsCopy` | Any string two panes print. |
| Optical alignment | `PacemarkApp/UI/OpticalLeading.swift` | `.opticalLeading(_:size:weight:)` for text starting a card line; `.capHeightCentered(size:weight:)` for mixed-size rows. Not for chip labels. |
| Meter rendering | `PacemarkCore/Models/MeterStyle.swift` (`MeterRecipe`) → `PacemarkSharedUI/MeterGauge.swift` | The pure format × shape × fill contract. `MeterGauge` is the popover's only meter renderer. |

**Shared UI module ownership.** `PacemarkSharedUI/` holds the popover's stateless pieces.

**Known gaps:**
- The compatibility Standard and Compact layouts are retained for upstream sync. The fork resolves the shipped Mac popover to Ledger through `Preferences.effectiveAccountLayout`. Those compatibility layouts have no named type ramp or spacing scale. Its values
  are local literals with WHY comments (card pad 13, rhythm 9). Match the neighbouring
  card code, and if you add a second use of a value, promote it (rule 2).

## Components — which one for which job

Use `PDSOpticalLayout` for measured card and chrome insets. Give the band a cap rail
for first-line text, a final text baseline, the visible bounds of controls, and the
end of any group rule that reaches the edge. The highest cap or control sets the top.
The lowest baseline, control or rule sets the bottom. Derive text rails from the
production font and the layout baseline so digits and descenders leave the same inset.
Keep interaction bounds separate. A Ledger fragment takes its header and bottom insets
from the same rhythm used to place it, including during a drag.

| Job | Use | Not |
|---|---|---|
| Content tile on the Mac popover or in Settings | `PDSCard` | Custom background + shadow; nested glass |
| Mac Settings section | `SettingsLedgerTile` inside `SettingsPaneScaffold` | Hand-rolled headers |
| Mac Settings row | `PDSRow`, `PDSToggleRow`, `PDSHelpText`, `PDSChip` | Raw `Toggle` + `Text` stacks |
| An adaptive table with shared header and row tracks | `PDSFittedColumns` and `PDSFittedRow` | Independent header and row breakpoints |
| Swatch / thumbnail picker | `SettingsSwatchButtonStyle` + `.selectionChrome` + `.settingsSelectionGroup` | Custom selection borders |
| Primary action (one per card) | `ClaudePrimaryButtonStyle` / `CodexPrimaryButtonStyle` | A second primary |
| An account's status + its recovery (sign in, try again, install, check now) on a popover card | `CardRowAction` — the sentence is the primary action, the secondary trails as a glyph; `CardRowStatusLine` / `CardRowWaitingLine` when there is nothing to open | A status sentence with a chip row under it |
| Any other text-labelled secondary button | `SetupChipButtonStyle` (`.regular` card foot, `.small` account row, Settings) | `HoverButtonStyle` on a word |
| Glyph-only control (refresh, +, …, copy, trash, chevron) | `HoverButtonStyle` | A chip container |
| A row of card actions | `CardActionRow` / `ActionChipFlow` | Manual `HStack` wrapping |
| Account / spend title line | `IdentityRow` | Re-deriving title recipe |
| Status line under an account | `StatusSentence` + `StatusSentenceSeverity` | Severity (meter) colours |
| Plan / period / stale capsule | `.identityCapsule`, `PlanCapsule` | Padding-sized capsules (they drift in height) |
| Usage meter | `UsageBarView` / `MeterGauge` via `MeterRecipe` | New bar drawing |
| One account on one line (Compact layout) | `CompactAccountRow` over a `CompactAccountRowRecipe`; its cells are `UsageBarView(compactLabel:)` | A new meter cell, or deciding windows in the view |
| Provider cards in one or two popover columns | `PopoverColumnsLayout` + `.layoutValue(key: PopoverColumn.self, ...)`, placed from `PopoverPlanModel` | A width that changes with data while open, `.offset` handovers |
| API spend line | `APISpendRow`, resolved from Core `APISpendPresentation` | A separate spend renderer |
| Provider cards across an iPad's width | `FlowingColumns` + `.flowingColumnsCard(id:)` | Fixed column counts, `.offset` handovers |
| Pending numeric-meter layout | Static `SkeletonMeter` beside the account's loading vessel | Animated skeletons, pulses |
| Loading and waiting vessel | `HalftoneVesselView` (shared), `MiniPill` (Mac rows) | `SetupMotion` drives slosh while working and drip while waiting for the user. |
| Provider mark | `ProviderLogoView` | Loading SVGs directly |
| Revealing a Settings sub-option | `.transition(.settingsReveal)` | Ad-hoc slide/scale |

For fitted tables, measure the header and formatted cell values in their production fonts
with `PDSFittedText`. Include native control bounds and use `PDSFittedMenuMetrics` with
`PDSFittedMenuLabel` for a borderless picker. Declare each track's role and fit policy.
Required tracks reserve their full measured width. A compactable track uses a defined
whole-term alternative or wraps. Stack tracks move below the primary line as a group.
Only arbitrary names or paths use `elideWithReveal`. Keep an identifiable prefix and
provide the complete string in hover help and the accessibility label.

Resolve one plan against the table's content rail and backing scale. Pass that plan
to the header and every row. Give each cell a stable `.pdsFittedColumn` and keep its
editor mounted across plan changes so resizing preserves focus and the draft. Reserve
room for the complete control on the secondary line. Assess the minimum-width plan for
every required label, quantity, unit and action.

For Settings pages with a table in each provider card, build one column specification for
the page, including the widest required headings and any shared control space. Use
`PDSSettingsTableRow` for headings and rows, taking the width from the card's actual
content proposal. Let one track absorb the remaining width so the outer columns and
the header divider meet both card content rails. Corresponding column ranges must
match across provider cards within 0.5 pt at 1× and 2×. Use `PDSSettingsTable` for a
heading and its rows as one card item. It owns the heading padding, leaving the
title-to-table spacing to the Settings card layout. A limit without a reading gets a
dimmed dash with hover and VoiceOver help.

The footer’s former multi-vessel Refresh animation and its reprint recipe are retired. The loading fixture still captures active refresh receipts, account checks, spend, and guided setup.

## Controls: which control for which job

Pick the control from the job, not from what SwiftUI makes easy. If no row fits, ask
before inventing a control. "Missing" means there is no PDS component yet: use the
native control as described, and add the component once a second view needs it (rule 2).

| Job | Use | PDS component | Not |
|---|---|---|---|
| On/off setting in a form row, takes effect at once | Switch, trailing | `PDSToggleRow` | Raw `Toggle` + `Text`; a checkbox in a form row |
| On/off per item in a table or list | Checkbox in its column | `PDSCheckboxCell` | A switch per row; +/- glyphs |
| On/off inside a dialog, sheet or callout | Checkbox, label on the right | Native `.toggleStyle(.checkbox)` | A switch |
| One of 2–4 short options | Segmented control | `PDSPickerRow` + `.pdsSegmented()` | A pop-up; segments for actions |
| One of 5–12 options | Pop-up button | `PDSPickerRow` + one PDS pop-up (today `.pdsFormPicker()`; see A2) | A segmented control past 4 segments |
| One of more than 12, or a long numeric range | Pop-up with curated presets, or a number field with stepper | PDS pop-up; `PDSNumberField` | A menu of every value |
| One choice inside a dense table cell | Borderless cell menu showing a checkmark on the current value | `PDSMenuValue` + `.pdsCellMenu()` around a `Picker` | A `Menu` of `Button`s with no current-value mark |
| One choice shown as a picture | Swatch or thumbnail group | `PDSSwatchGroup`, `SettingsSwatchButtonStyle`, `.selectionChrome` | Custom selection borders |
| Several of up to 4 | Inline checkboxes or choice chips in one row | `PDSCheckboxCell` in tables, native labelled checkboxes or `PDSChoiceChipStyle` for short labels | A pop-up with checkmarks |
| Several of 5 or more, or a list that grows (accounts, limits) | Pop-up-style button whose title is a summary ("3 of 5 accounts"), opening a popover with a checkbox list, Select All / Select None at its foot | `PDSCheckboxPopover` | An `NSMenu` or `Menu` with checkmarks: it closes on every click |
| Ordered numeric range where feel matters (tolerance, size) | Slider with the current value shown in tabular figures beside it | `PDSSliderRow` | A slider with no value; a segmented row of numbers |
| Exact number with small steps (minutes, percent, count) | Rounded-border number field plus stepper; commit on Return or focus loss, clamp on commit | `PDSNumberField` | A slider; a pop-up of every number |
| Time of day | `DatePicker(.hourAndMinute)` in `.stepperField` style, as "From [time] to [time]" | Missing (`PDSTimeRange`; pattern in `WarmUpSettingsTile`) | Free text; two pop-ups |
| Colour, free choice | Native colour well, no opacity | Missing (`PDSColorWell`; pattern in `PaceToleranceSettingsTile.colorWell`) | A hex text field; custom pickers |
| Colour from a fixed palette | Swatch group | `PDSSwatchGroup` | A colour well |
| Free text (names, labels, keys) | Rounded-border field; secret values in `SecureField`; commit on Return or focus loss | Native | Committing on every keystroke |
| Optional or advanced options in a form | Collapsible group | `PDSDisclosureGroup` | Native `DisclosureGroup`; hand-built chevron buttons |
| Optional detail inside a setup card ("Rather run it yourself?") | Small inline disclosure | Missing (`PDSInlineDisclosure`) | A second hand-built chevron button |
| Primary action (one per card) | Filled button | `ClaudePrimaryButtonStyle` / `CodexPrimaryButtonStyle` | A second primary; custom filled buttons |
| Any other text action | Chip button | `SetupChipButtonStyle` (`.small` in Settings and account rows) | `.bordered`, `.borderless`, `.link` or `.plain` on a word |
| Glyph-only action (refresh, +, -, …, copy, trash) | Glyph button with hover plate, tooltip and accessibility label | `HoverButtonStyle` | `.plain` or `.borderless` glyphs |
| Overflow actions for a row | Ellipsis menu | `PDSOverflowMenu` | A second ellipsis chrome |
| Link to a web page | `Link` with the PDS link ink and an up-right arrow | `PDS.Ink.link` | `.buttonStyle(.link)` on an in-app action |
| Destructive action | Chip or menu item with `role: .destructive`, then a confirmation | `SetupChipButtonStyle` + `.confirmationDialog` | Acting on first click when the loss can't be undone |
| Confirm a small action next to its trigger | Popover anchored to the trigger, Cancel default | `PDSConfirm` | An app-modal alert |
| Confirm an action with wider effect | Confirmation dialog on the window | `.confirmationDialog`; `NSAlert` only with no window | A popover |
| Multi-step or input-heavy task | Sheet with a footer | Native `.sheet` with `PDSSheetFooter` | A popover; a separate window |
| Problem the user must know about now and can't see inline | Alert | `.alert` | An alert for a row that is still on screen |
| Inline status or error under a control or row | Status line with severity ink and symbol | Popover: `StatusSentence` + `StatusSentenceSeverity`; Settings: `PDSStatusLine` | `PDSHelpText` for errors |
| Nothing to show yet | Empty state: one sentence, plus one action when the user can fix it | `PDSEmptyState` in Settings and `LedgerEmptyTile` in the popover | "Click X to…" copy pointing at another control |
| Banked reset the user can spend | Reset chip as a button, opening a confirm popover | `LedgerChip` + `LedgerResetChipStyle` (promote: `PDSActionChip`) | A chip that acts with no confirmation |
| Restore defaults | "Reset to Default", "Reset Colors", "Reset Order" chip | `SetupChipButtonStyle(.small)` | `.link`; a menu item |
| Alerts from Pacemark | Menu-bar callout | `MenuBarCallout` | System notifications; buttons inside the callout |

### Rules

1. **Switch or checkbox.** A switch is a form row's one trailing control and acts at once
   (`PDSToggleRow`). Use a checkbox when the on/off sits in a table column, in a group of
   related options, or inside a dialog, sheet or popover. Never put a switch in a table
   row. A provider card header may carry one small switch beside Add Source, as DESIGN
   already allows.
2. **Single choice by count.** 2–4 short options (each about 12 characters or fewer) use
   a segmented control. 5–12 use a pop-up button. More than 12 use curated presets in a
   pop-up, or a number field with a stepper when any value in the range is valid. Count
   the options at their largest, including options that only appear on some displays.
   A pop-up placed inside a sentence (the reminder unit) may have 2–4 options.
   Accounts’ Refresh every uses a number field and stepper for 1–60 minutes, with a
   default of 1 minute until the user saves a choice.
3. **Every single-choice menu marks the current value** with a checkmark. Build it as a
   `Picker` so the mark comes for free. A `Menu` of `Button`s is for actions only.
4. **Multi-select never lives in a menu.** Menus close on each click. Use inline checkboxes
   or choice chips for up to 4 options, and a checkbox list in a popover for more or for
   lists that grow.
   The button's title summarises the selection ("All accounts", "3 of 5 accounts"). The
   popover stays open until the user clicks outside it or presses Escape.
5. **Sliders show their value.** A slider sits with its value in tabular figures beside
   it, reserved at its widest ("50 points"), and accepts arrow keys and VoiceOver
   increment. Use a slider when the range is ordered and the exact value matters less than
   the feel. Use a number field with a stepper when the user has a number in mind.
   Menu Bar › Style uses sliders for Icon size, Stroke width and Logo scale. They
   snap to the supported values and update the preview live.
6. **Time and colour stay native.** Times use the stepper-field `DatePicker` in the
   user's time zone. Free colours use the native well without opacity; fixed palettes use
   swatches.
7. **Destructive actions confirm when the loss can't be undone** (remove a key, delete a
   login, sign out, spend a banked reset). The trigger names the action ("Remove Key"). The
   confirmation names it again as a question ("Remove this key?"), says what is lost in one
   sentence, and uses the same verb on the confirming button with `role: .destructive`.
   Escape cancels. Return cancels or leaves the confirmation open. Actions that only hide
   something, or that the user can redo in one click (remove a reminder row, hide a meter),
   act at once.
8. **Popover, sheet or alert.** A popover confirms or edits one small thing beside its
   trigger and closes on an outside click. A confirmation dialog confirms an action that
   reaches beyond the row. A sheet holds a multi-step or multi-field task and has a
   footer. An alert is for a problem the user can't see inline. Never stack them.
9. **Disclosure.** Optional and advanced options sit in a `PDSDisclosureGroup`, collapsed
   by default, titled with a noun ("Advanced") or a summary ("3 reminders"). Values inside
   are kept while it is collapsed. Never build a disclosure from a chevron and a button.
10. **Inline errors and status.** Show a problem on the row or control it concerns, as one
    sentence in sentence punctuation with severity ink and a symbol: attention
    (`exclamationmark.triangle`) for "paused" or "couldn't", critical for "refused". Help
    text (`PDSHelpText`) is for explanations only, never for errors. Clear the message when
    the user edits the control it is about.
11. **Button placement.** In a form row the action is the trailing control. Card-wide
    actions sit trailing at the card's foot. Dialog and sheet footers put Cancel before
    the rightmost action. Return can invoke that action when it is safe to commit. A
    secondary action (Rescan, Back) sits leading. Show at most one primary action per card.
12. **Button titles use title case** ("Use Reset", "Show Full Name", "Reset to Default"),
    as do menu items and dialog buttons. Add an ellipsis when the button asks for more
    input before acting ("Add Source…", "Check for Updates…"). Labels,
    switches, checkboxes, segments, pop-up values, chips, section headers and help use
    sentence case.
13. **Empty states** say what will appear here in one sentence ("No reminders.") and, when
    the user can fix it, offer one chip button that does it ("Add Reminder", "Open
    Accounts"). Don't tell the user to click a control elsewhere on the screen.
14. **Menu-bar callouts** carry one short reading and no controls. A click dismisses the
    callout; VoiceOver gets **Dismiss Alert**. Anything the user must decide goes to the
    popover or Settings.
15. **The reset chip is a button only when it can act.** A banked-reset chip with an offer
    has a button trait, a hover plate, the label "Use a reset, N left", and opens a
    confirm popover (rule 7). Without an offer it is a plain state chip with a tooltip and
    no hover plate.

## Verifying a UI change

- Fast headless check: `swift run Pacemark --render-popover <dir> [--meter-style …]`. This
  is a sanity check only, not final evidence (see `BUGS.md`).
- Final check: `swift run Pacemark --demo <scenario>` in the live popover, both light and
  dark appearances. Ask before driving the screen.
- Motion and performance: a still proves layout, not what moved or what it cost. Check frames
  and body counts offscreen, before and after, per
  `docs/solutions/ui/swiftui-snappiness-offscreen-measurement-and-hot-spot-checklist.md`.
- Check both appearances, and Increase Contrast/Reduce Transparency (tiles fall back to
  solid + separator).
- Design explorations and plans are kept outside the repo; the decision anchors cited in code
  comments (KTD, R, SM…) refer to them. Durable learnings live in `docs/solutions/`.

### Measured Mac layout

Rows in a form card share the same trailing control edge. Use one divider below a table’s column headings. Allow 8pt from header ink or controls to either vertical edge of the header and 8pt between table columns. Single-line rows share a height, as do rows with help in the same card. Enabled text and links need 4.5:1 contrast on the rendered surface. Disabled text and checkbox outlines need 3:1. When a master switch is off, show its row and help. Reveal dependent controls when it turns on, using standard Settings motion and respecting Reduce Motion. Preserve their stored values while hidden.

### Notification settings and alerts

Allow notifications is in the first card in Settings › Notifications. Turning it off hides the delivery choices below and keeps their values. The same card always offers **Show Examples** with “Plays each alert under your menu bar.” The button changes to **Stop Examples** during playback.

Pacemark alerts appear beneath its menu-bar item. The callout uses native popover material, a hairline border and a soft shadow. Its single line uses 12 pt regular type with 6 pt vertical and 10 pt horizontal padding. The panel fits the text up to 300 pt and stays at least 8 pt from the display edges. The small caret points to the gauge centre, the leading edge of the strip when a live alert’s limit is hidden, or the Pacemark mark when the strip is empty. The selected gauge uses a low-opacity tint of its pace colour, or a neutral plate when it has no current pace tier. The plate fades with the callout. With Reduce Motion both appear and dismiss immediately.

Simultaneous alerts take turns, with a short gap between callouts. A hidden alert keeps its remaining reading time until the menu bar is available or the alert expires or is withdrawn. Hover pauses the eight-second dismissal. Clicking a live alert dismisses it. VoiceOver announces the reading once with units spoken in full and offers **Dismiss Alert**.

Callout copy is one short reading with no provider or account name. Use the popover’s short limit label and compact duration, as in “Weekly runs out in about 1d 22h” or “5h runs out in about 2h 10m”. An under-pace nudge gives the quota left and how far through the window it is, as in “Weekly: 99% left, half the week gone”. An empty limit says “reports 0% left” unless the provider reports that the limit is reached. Use “Banked a reset, 2 now”, “Signed out, sign in again”, “Used a reset before it expired”, “Couldn’t use an expiring reset” and “Used a reset” for account and reset activity.

Each example lasts about three seconds and points to a matching visible meter or to the Pacemark item. Clicking the callout or choosing **Skip Example** with VoiceOver moves to the next one. Examples play with the delivery switches off and leave alert and account state alone. The native `--demo <scenario> --demo-callouts` launch loops through the same sequence.

All notification switches default to on. The default reminders cover weekly limits and billing periods, with 3 days at 50% remaining, 1 day at 25%, and 6 hours at 25%, in that order.
