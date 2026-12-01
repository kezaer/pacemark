# Pacemark Design System

Read before adding or changing UI. The tokens live in code, and the comments beside each one
hold its rationale (anchors like `R2C19`, `PA11b`). This file is the index: where each token
lives, which component does which job, and the rules for extending them.

## Mac Settings and popover

The shared SwiftUI components live in `Sources/PacemarkSharedUI/DesignSystem/PDS.swift`.
Use `Space` (4, 8, 12, 16 and 24 pt), `Radius`, `Typography`, `Ink` and `Metrics`.
Pane titles use 20 pt semibold, rows use 13 pt, help uses 11 pt and caps use
10 pt semibold with 0.6 pt tracking. Numbers that update in place or sit in a column
(percentages, counts, countdowns, ages, money, clocks) use tabular figures through the
`Typography.number`, `numberLarge`, `numberSmall` and `capsNumber` tokens; AppKit text uses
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
glass and native material selection in `PDSSurface`. Card headers use a fixed height and centre marks, titles, chips and small controls between the top edge and divider. Centre row content between its boundaries. The Mac host supplies the existing tuning and accessibility overrides.

Section headers contain the title, an optional count chip and an optional read-only caption. A caps header must never repeat the first row label. Place a single setting in its related tile as a normal row. Place interactive controls in content rows. Accounts provider cards keep the provider switch and Add Source action together in their header because both apply to the whole provider.

`PDSCard` and `PDSCapsHeader` define section chrome. `PDSRow`, `PDSPickerRow`
and `PDSToggleRow` centre controls and share a divider. `PDSColumns` aligns
text to the leading edge and tabular numbers to the trailing edge. A menu column
has a fixed width, a leading truncated value and a trailing chevron. Its header
uses the same width. Use `PDSChip` for metadata, `PDSHelpText` for explanations,
`PDSHoverTip` for delayed panel help and `PDSSidebarRow` for navigation.

Run `swift run Pacemark --render-design-system <directory>` for both gallery sheets.
`Scripts/check-design-system.sh` checks Mac UI and shared views in CI. Document
measured renderer exceptions in `Scripts/design-system-allowlist.txt`.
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
   direction uses green within 10 percentage points, yellow up to 20 points, and red beyond
   20 points by default. Settings › General lets users adjust both inclusive limits and
   choose an sRGB color for On Pace, Off Pace, and Far Off Pace. Each choice applies in
   both appearances. Restoring the colors brings back the appearance-specific palette.
   A custom fill keeps its chosen color. Pace numerals use the normal text ink when a
   custom color has insufficient contrast for small text.
   Without pace evidence, green means above 50% left, yellow means above 15%
   through 50%, and red means 15% or less. Both dark critical fills have accepted contrast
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
7. **Provider parity** (AGENTS.md): styling reaches Claude, Codex, Grok, Cursor, Antigravity, Copilot, and OpenCode alike.
   Per-provider values go through `ProviderStyle`. Never special-case one provider's look inline.
8. **Chrome is restrained and layered.** Low-alpha fill + faint ring + 1pt inset lip + 1pt
   shadow. Never a bright rim (keep it ≤ ~0.15 white in dark). Content tiles are never a
   second `.glassEffect` (glass is only for the shell and controls).

## Settings and ledger alignment

- A form row includes its title, optional help and trailing control. Center the control on the entire row and use 8 pt of padding above and below its content. Place dividers between complete rows.
- Use a bordered native pop-up for form choices. Reserve the borderless menu and chevron for dense table cells. Use the PDS scheme-specific link ink on translucent cards.
- In Settings tables, align account names with their provider heading text, inset past the provider mark. Align numeric headings with the trailing edge of their values. Leave 12 pt between adjacent reading headers and truncate long headings at the tail.
- In the Ledger, account names start at the card header mark's painted leading edge, at one weight and full ink, stale accounts included. Limit rows sit under the name in sentence case ("5h", "Weekly", "Fable"), secondary ink, past the mark slot. An account with two or more limit rows groups them with a 1.5 pt rounded rule in the grouping-rule ink (separator at 55%). The rule is centred under a reference "M" of the name font, so every account shares one x, and overhangs the first and last label centres by 6.5 pt. It is decorative and hidden from VoiceOver, which reads the name and then each limit in order. Single-limit accounts keep their reading on the name line. Accounts in a card have no divider; the divider slot stays, so spacing is unchanged.
- A transiently stale account keeps its last readings, dimmed, with a Stale badge. Its reset column shows the reading's age ("2h ago"), and a card whose every account is stale heads that column READ. The footer names up to two stale accounts ("Updated 1m ago · Grok stale", with the account name when the provider shows several) and falls back to a count ("3 stale") when more are stale or the names do not fit. Setup and sign-in status ("1 needs sign-in") replace the whole line.
- The Settings header mark fits the navigation glyph column. The title and version share the navigation labels' leading edge. Leave 12 pt between the header and list.
- Beside percentages use a font size equal to half the rendered ring diameter. Label size controls only the label band. Reserve at least 2 pt above and below labeled status-item artwork.
- Center pane specimens in a full-width Preview card. Summary tiles and their pickers share equal columns.

Popover window choices stay saved through partial readings and temporary account absences.
Each account keeps its 32 most recent hidden window choices.

A menu-bar strip reserves one shared label band whenever any meter has a label. Unlabelled gauges in that strip share the labelled gauge’s baseline.
A signed-out account uses a dotted ring in its configured meter. The status item’s
accessibility label announces when an account needs sign-in.

Fresh Settings windows open on General unless the action specifies a pane. A standard
Settings action brings a visible window forward on its current pane. New menu-bar
configurations use Base for Icon size, and existing selections retain their saved size.

The popover starts with the scrollable card list at the shell’s top inset. Optional summary tiles scroll with the cards. The footer stays visible as the window shortens. It shows setup status in place of the freshness stamp while a card needs input. Refresh, Settings and Quit have 40 pt hit areas and 4 pt gaps in every layout. The card viewport starts at the same inset above and beside the cards. Refresh shows activity and disables itself while a user refresh runs. The sliders button closes the popover and opens Settings on General, including when the window is already open. The popover handles ⌘, and ⌘R. When macOS limits the menu bar item, reopening Pacemark from Spotlight or Finder still takes users directly to Menu Bar settings.

The Ledger aligns the trailing edges of banked-reset chips in a shared column 12 pt before the leading edge of the pace column, including on account headers whose bars appear on the rows below. Reserve the status badge before fitting the full name and plan, and drop the plan first. Remembered rows share a status start, and rows without a chip can use that space for their identity.

In General’s Reading a meter diagram, the three numbered callouts share a row above the artwork. The legend sits to the right, centred alongside the diagram.

## Where tokens live

All paths are under `Sources/`.

| Concern | Token home | Notes |
|---|---|---|
| Motion | `PacemarkSharedUI/PacemarkMotion.swift` | `settle` (house curve, 200ms), `quickSettle`, `pressDown` + `pressScale` 0.96, `hoverIn`/`hoverOut` (glyph pills), `rowHoverIn`/`rowHoverOut` (plain ease for full-width rows whose ink changes on hover), `valueSpring` (critically damped, never overshoots a value), `reorder`, `paneIn`/`paneOut`, `partIn`/`partOut`. Reduce Motion: wrap with `resolved(_:_:reduceMotion:)`, `fade`, `numericText`. AppKit event detection and window curve stay in `PacemarkApp/UI/PacemarkMotion+AppKit.swift`. |
| Brand & semantic colour | `PacemarkCore/Models/BrandColorValues.swift` | `PacemarkBrandColorValues`, `PacemarkBrandRamp` (OKLCH), `PacemarkColorValues` (text inks, hairlines, wells, fills), `PacemarkSeverityColorValues`. SwiftUI-free. |
| Colour call surface (shared by both apps) | `PacemarkSharedUI/ProviderStyle.swift` | `accent`, `textAccent`, `secondaryText`/`tertiaryText`, `accountTitleInk`, meter inks, `severityColor`/`severityFill`, `recessedWell`, CTA gradients, SVG mark per scheme. |
| Popover shell | `PopoverCardMetrics` (`PopoverView.swift`) | Shell width 384, margin 19, card width derived from them. `shellWidth(columns:)` is 384 for one column and 750 for two (two cards plus the 20pt gap); `cardsHeightCap` 640 is where one column becomes two, and where two columns scroll. With Scroll vertically, `verticalCardsHeightCap` scrolls at the screen's free height less `popoverChromeHeight`, at most 900 (a 300 guard covers a bad screen reading). The chrome budget covers footer, spacing and screen clearance. |
| Popover columns | Core `AccountColumnsPlanner` (`Models/AccountColumnsPlan.swift`) → `PopoverPlanModel` → `PopoverColumnsLayout` | Card pad 13, card gap 20, account gap 26 (Standard) or 4 (Compact). Never more than two columns. |
| Compact account row | `PacemarkApp/UI/CompactAccountRow.swift` (`CompactAccountRow`, `CompactCardHeader`), decided by Core `CompactAccountRowRecipe` | Approved 2026-10-13: row 26, rows 4 apart, title 13 semibold, cells 84 wide and 12 apart, cell numeral 15 semibold, no per-cell label. One `CompactCardHeader` per card (26pt: 11pt tertiary "5h left"/"wk used" right-aligned over each number column, the provider name over the account names, one hairline) repeats in each column a split card occupies. Meters draw as the Micro twin of the user's style. A Standard section among Compact rows sits 11pt further out each side. |
| Ledger account row and summary | `PacemarkApp/UI/Ledger/`: `LedgerMetrics`, `PopoverLedgerType`, `LedgerAccountRow`, `LedgerSummaryStrip`. Decisions in Core `LedgerRowRecipe` and `PopoverSummaryRecipe`. | 36pt rows with a 70pt pace bar and monospaced percentage and reset columns. Multi-window accounts list every shown window under the identity line in 22pt sentence-case rows grouped by the limit rule (`LedgerMetrics.limitRule*`). A single reading can sit on the identity line when there is no status message. Settings › Popover uses a shared table with a checkbox per account window. Hiding every window keeps the account’s identity and status visible. Optional summaries use the shown windows and the same pace bar for quota. Pace numerals use `PDS.Ink` warning and critical tokens. Ledger sections use `PDSCard`. Fixed-height summary tiles share `PDSCardSurface`. |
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

| Job | Use | Not |
|---|---|---|
| Content tile on the Mac popover or in Settings | `PDSCard` | Custom background + shadow; nested glass |
| Mac Settings section | `SettingsLedgerTile` inside `SettingsPaneScaffold` | Hand-rolled headers |
| Mac Settings row | `PDSRow`, `PDSToggleRow`, `PDSHelpText`, `PDSChip` | Raw `Toggle` + `Text` stacks |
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

The footer’s former multi-vessel Refresh animation and its reprint recipe are retired. The loading fixture still captures active refresh receipts, account checks, spend, and guided setup.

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

Allow notifications is the first card in Settings › Notifications. With the switch off, the card shows only the switch and its help. Turning it on reveals Alert style, the preview, and the notification settings below it. Keep dependent choices stored while they are hidden.

In the Menu Bar is the default and needs no macOS notification permission. The callout uses native popover material, a hairline border, and a soft shadow. Its single line uses 12 pt regular type with 6 pt vertical and 10 pt horizontal padding. The panel fits the text up to 300 pt and stays at least 8 pt from the display edges. The small caret points to the gauge centre, the leading edge of the strip when the limit is hidden, or the Pacemark mark when the strip is empty. The selected gauge uses a soft filled plate and fades with the callout. With Reduce Motion both appear and dismiss immediately. Simultaneous warnings take turns, with a short gap between callouts. A hidden alert keeps its remaining reading time until the menu bar is available or the alert expires or is withdrawn. Hover pauses the eight-second dismissal. Clicking the callout dismisses it. VoiceOver announces the reading once with units spoken in full and offers Dismiss Alert.

The selected gauge’s plate uses a low-opacity tint of the same pace colour as its fill. Gauges without a current pace tier use a neutral plate.

Callout copy is one short reading with no provider or account name. Use the popover’s short limit label and compact duration, as in “Weekly runs out in about 1d 22h” or “5h runs out in about 2h 10m”. Use “Weekly is barely used” for under-use, “Banked a reset, 2 now” for a banked reset and “Signed out, sign in again” for sign-out.

All notification switches default to on. The default reminders cover weekly limits and billing periods, with 3 days at 50% remaining, 1 day at 25%, and 6 hours at 25%, in that order.

With macOS Notifications selected and the master switch on, an undecided macOS permission adds an **Allow** action inside the same card. Enabling the master in this style also requests permission immediately if macOS has yet to ask. Both actions share the popover’s serialized request. When macOS denies permission, show the reason and **Open System Settings…** in the card. Disabled rows use the shared disabled ink for titles, headings, help and choice-chip labels. Selected chips keep their checkmark with a neutral outline. A macOS denial suspends the enabled delivery choices until permission is granted or the alert style changes to In the Menu Bar.

Banner copy lives in Core (`PaceCoachContent`, `NotificationContent`) and passes the copy check. State plain facts in sentence case without exclamation marks. Name a limit as the popover row shows it ("5h", "Weekly"; model rows keep their period, "Fable weekly"), with the provider and, when the provider shows several accounts, the account label in parentheses ("Claude Weekly (Work)", "Claude (Work) signed out"). A fast-use title says "Claude Weekly is running out fast"; a slow one "is barely used". A fast-use body gives the projected run-out. An empty limit says "reports 0% left" unless the provider itself says the limit is reached. Name a clock time only when the reset's precision supports one; a day-only reset names the day. Round durations by size with one hedge word: under 6 hours to 5 minutes ("about 1 hour 25 minutes"), under a day to the hour, then days and hours, spelled out as the sentence rule above says. A grouped banner names each account once ("Claude (Work): 5h … and Weekly …"), lists at most three limits, each with its own fact (run-out, reset with its clock time where the precision allows, or what is left), then "and N more", with "and" before the last item; a group whose sources disagree never claims that every member reports zero. Warnings play a sound; praise is passive and silent, also while Pacemark is frontmost. Preview every variant with `swift run Pacemark --render-notifications <directory>`.
