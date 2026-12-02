# Proposal: rules for which control to use

Status: approved. The current rules live in [DESIGN.md](../../DESIGN.md#controls-which-control-for-which-job).
Audit base: `origin/main` at `141f285`. PR #57 subsequently resolved A1.

PR #59 resolved A8 by removing the Forget History control and its help text. The audit
below records the original finding.

DESIGN.md covers copy, type, spacing, colour and layout, but it never says which control
fits which job. Agents reach for whatever SwiftUI makes easy. The clearest case is
Settings › Notifications › Accounts: a multi-select built as a pop-up menu with checkmarks.
The menu closes after every click, so choosing three accounts takes three trips. (A separate
PR replaces it with a checkbox list in a popover.)

This proposal has three parts:

1. **[Proposed DESIGN.md text](#1-proposed-designmd-text)**: a new "Controls" section, to paste
   verbatim after "Components: which one for which job".
2. **[Audit](#2-audit)**: every place the app breaks the proposed rules today.
3. **[Automatic checks](#3-proposed-automatic-checks)**: patterns `Scripts/check-design-system.sh`
   could flag.

Sources: the macOS Human Interface Guidelines (toggles, pop-up buttons, segmented controls,
sliders, steppers, disclosure controls, alerts, sheets, popovers, buttons) and Pacemark's
existing patterns in `PDS.swift`, `SettingsLedgerChrome.swift`, `ClaudeSetupViews.swift`
(`SetupChipButtonStyle`) and `HoverButtonStyle.swift`.

---

## 1. Proposed DESIGN.md text

> Paste everything between the two rules below into DESIGN.md as a new `## Controls`
> section, directly after `## Components — which one for which job`.

---

## Controls: which control for which job

Pick the control from the job, not from what SwiftUI makes easy. If no row fits, ask
before inventing a control. "Missing" means there is no PDS component yet: use the
native control as described, and add the component once a second view needs it (rule 2).

| Job | Use | PDS component | Not |
|---|---|---|---|
| On/off setting in a form row, takes effect at once | Switch, trailing | `PDSToggleRow` | Raw `Toggle` + `Text`; a checkbox in a form row |
| On/off per item in a table or list | Checkbox in its column | Native `.toggleStyle(.checkbox)` (missing: `PDSCheckboxCell`) | A switch per row; +/- glyphs |
| On/off inside a dialog, sheet or callout | Checkbox, label on the right | Native `.toggleStyle(.checkbox)` | A switch |
| One of 2–4 short options | Segmented control | `PDSPickerRow` + `.pdsSegmented()` | A pop-up; segments for actions |
| One of 5–12 options | Pop-up button | `PDSPickerRow` + one PDS pop-up (today `.pdsFormPicker()`; see A2) | A segmented control past 4 segments |
| One of more than 12, or a long numeric range | Pop-up with curated presets, or a number field with stepper | PDS pop-up; `PDSNumberField` | A menu of every value |
| One choice inside a dense table cell | Borderless cell menu showing a checkmark on the current value | `PDSMenuValue` + `.pdsCellMenu()` around a `Picker` | A `Menu` of `Button`s with no current-value mark |
| One choice shown as a picture | Swatch or thumbnail group | `PDSSwatchGroup`, `SettingsSwatchButtonStyle`, `.selectionChrome` | Custom selection borders |
| Several of up to 4 | Inline checkboxes or choice chips in one row | Native checkboxes (missing: `PDSCheckboxGroup`) or `PDSChoiceChipStyle` for short labels | A pop-up with checkmarks |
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
| Overflow actions for a row | Ellipsis menu | `accountActionsMenuChrome()` (promote to PDS: `pdsOverflowMenu()`) | A second ellipsis chrome |
| Link to a web page | `Link` with the PDS link ink and an up-right arrow | `PDS.Ink.link` | `.buttonStyle(.link)` on an in-app action |
| Destructive action | Chip or menu item with `role: .destructive`, then a confirmation | `SetupChipButtonStyle` + `.confirmationDialog` | Acting on first click when the loss can't be undone |
| Confirm a small action next to its trigger | Popover anchored to the trigger, Cancel default | `PDSConfirm` | An app-modal alert |
| Confirm an action with wider effect | Confirmation dialog on the window | `.confirmationDialog`; `NSAlert` only with no window | A popover |
| Multi-step or input-heavy task | Sheet with a footer | Native `.sheet`; footer missing (`PDSSheetFooter`) | A popover; a separate window |
| Problem the user must know about now and can't see inline | Alert | `.alert` | An alert for a row that is still on screen |
| Inline status or error under a control or row | Status line with severity ink and symbol | Popover: `StatusSentence` + `StatusSentenceSeverity`; Settings: `PDSStatusLine` | `PDSHelpText` for errors |
| Nothing to show yet | Empty state: one sentence, plus one action when the user can fix it | Popover: `LedgerEmptyTile`; Settings missing (`PDSEmptyState`) | "Click X to…" copy pointing at another control |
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
   General’s Refresh every uses a number field and stepper for 1–60 minutes, with a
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
7. **Destructive actions confirm when the loss can't be undone** (erase history, remove a
   key, delete a login, sign out, spend a banked reset). The trigger names the action
   ("Forget History…", "Remove Key"). The confirmation names it again in the title as a
   question ("Forget usage history?"), says what is lost in one sentence, uses the same
   verb on the confirming button with `role: .destructive`, and makes **Cancel the
   default** (Return and Escape both cancel). Actions that only hide something, or that
   the user can redo in one click (remove a reminder row, hide a meter), act at once.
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
    the default button, the default button rightmost with Return; a secondary action
    (Rescan, Back) sits leading. Show at most one primary action per card.
12. **Button titles use title case** ("Use Reset", "Show Full Name", "Reset to Default"),
    as do menu items and dialog buttons. Add an ellipsis when the button asks for more
    input before acting ("Add Source…", "Forget History…", "Check for Updates…"). Labels,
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

---

## 2. Audit

Walked: every Settings pane (General, Menu Bar, Popover, Accounts and its Add Source sheet,
Notifications, Warm-up, Expiring Resets, API Spend, About), the popover (Ledger rows, footer,
empty tile, reset confirmation), the Claude and Codex setup cards, the sign-in and reset
confirmations, the migration notice, the status-item context menu and the menu-bar
callout. This is a code audit of `origin/main` at `141f285`. Live captures on the QA virtual
display were not needed to place any finding; the items marked *verify* should be checked there
before they are fixed.

Effort: **S** is one file and under an hour with tests. **M** needs a new shared component or
touches several files. **L** would need a product redesign (none found).

| # | Where | Now | Should be | Rule | Effort |
|---|---|---|---|---|---|
| A1 | `Sources/PacemarkApp/UI/NotificationsSettingsPane.swift:193`, `:329`; `Sources/PacemarkApp/UI/Settings/SettingsPopUpMenu.swift:16`, `:76` | Accounts multi-select is an `NSPopUpButton` checklist that closes on every click | Summary button opening a checkbox-list popover; then delete the `summary` checklist mode | 4 | M (in flight in a separate PR) |
| A2 | `Sources/PacemarkApp/UI/Settings/GeneralPane.swift:45`, `Sources/PacemarkApp/UI/Settings/SettingsPopUpMenu.swift:8`, `Sources/PacemarkApp/UI/ReminderRuleRow.swift:277` | Three pop-up implementations: SwiftUI small (`pdsFormPicker`), AppKit regular, AppKit fixed 76 pt | One PDS pop-up with one size and bezel | 2 | M |
| A3 | `Sources/PacemarkApp/UI/Settings/GeneralPane.swift:41` | Refresh every: a pop-up of 60 items (1–60 min) | Curated presets (1, 2, 5, 10, 15, 30 min, 1 hour) or a number field with a stepper | 2 | S (presets are a product call) |
| A4 | `Sources/PacemarkApp/UI/Settings/MenuBarStyleTile.swift:17` | Icon size: segmented, up to 7 segments | Pop-up | 2 | S |
| A5 | `Sources/PacemarkApp/UI/Settings/MenuBarStyleTile.swift:27` | Stroke width: segmented, 5 numeric segments | Pop-up (or slider with value) | 2, 5 | S |
| A6 | `Sources/PacemarkApp/UI/Settings/MenuBarStyleTile.swift:33` | Logo scale: segmented, 5 percentage segments | Pop-up (or slider with value) | 2, 5 | S |
| A7 | `Sources/PacemarkApp/UI/Settings/MenuBarStyleTile.swift:26` | Native `DisclosureGroup("Advanced")` | `PDSDisclosureGroup` | 9 | S |
| A8 | `Sources/PacemarkApp/UI/Settings/PaceToleranceSettingsTile.swift:212` | Forget History erases usage history on first click | "Forget History…" plus a confirmation with `role: .destructive` and Cancel default | 7 | S |
| A9 | `Sources/PacemarkApp/UI/Settings/PaceToleranceSettingsTile.swift:209` | Erase failure shown as neutral help text | Attention status line | 10 | S |
| A10 | `Sources/PacemarkApp/UI/NotificationsSettingsPane.swift:248` | Reset to Defaults uses `.buttonStyle(.link)` | `SetupChipButtonStyle(.small)`, trailing at the well's foot, "Reset to Default" naming | 11, table | S |
| A11 | `Sources/PacemarkApp/UI/NotificationsSettingsPane.swift:321` | Applies to: three `PDSChoiceChipStyle` chips | Three inline checkboxes, or approve choice chips as the house multi-select for ≤ 4 short scopes | 4 | S (needs a decision) |
| A12 | `Sources/PacemarkApp/UI/Settings/MenuBarMeterTable.swift:193` | Show/hide meter: +/- glyph with `.buttonStyle(.plain)` | `HoverButtonStyle` (keep +/-: it moves the row between lists) | table | S |
| A13 | `Sources/PacemarkApp/UI/Settings/MenuBarMeterTable.swift:228` | Limit cell is a `Menu` of `Button`s; the current limit has no checkmark | `Picker` inside `.pdsCellMenu()` so the current value is marked | 3 | S |
| A14 | `Sources/PacemarkApp/UI/Settings/APISpendSettingsPane.swift:63` | Track spending: raw `Toggle(.switch)` inside `PDSPickerRow` | `PDSToggleRow` | 1 | S |
| A15 | `Sources/PacemarkApp/UI/Settings/APISpendSettingsPane.swift:84` | Key save errors as neutral help text | Status line with severity | 10 | S |
| A16 | `Sources/PacemarkApp/UI/Settings/APISpendSettingsPane.swift:259`, `:266` | Save chip then a `.borderless` Cancel after it | Cancel then Update, both chips | 11 | S |
| A17 | `Sources/PacemarkApp/UI/Settings/ExpiringResetsSettingsPane.swift:18` | Empty state is bare help text with no way forward | Empty state with an "Open Accounts" chip | 13 | S |
| A18 | `Sources/PacemarkApp/UI/Settings/ExpiringResetsSettingsPane.swift:28`, `:75` | "Paused" messages in neutral help ink | Attention status line | 10 | S |
| A19 | `Sources/PacemarkApp/UI/Settings/WarmUpSettingsTile.swift:32` | Paused warning hand-built from `Label` + popover sentence font | Shared Settings status line | 10 | S |
| A20 | `Sources/PacemarkApp/UI/Settings/WarmUpSettingsTile.swift:190` | Turn-off is a `power` glyph with `.borderless`; `power` already means Quit in the popover | `HoverButtonStyle` with a glyph that doesn't mean Quit (e.g. `xmark.circle`) | table | S |
| A21 | `Sources/PacemarkApp/UI/AccountsSettings/AccountsSettingsProviderGroup.swift:47` | "Off · not read" is a hand-built chevron disclosure | `PDSDisclosureGroup` (or a shared inline disclosure) | 9 | S |
| A22 | `Sources/PacemarkApp/UI/AccountsSettings/AccountsSettingsProviderGroup.swift:105` | Empty state says "Click Add Source to track one." | "No accounts yet." with the Add Source chip beside it | 13 | S |
| A23 | `Sources/PacemarkApp/UI/AccountsSettings/AccountsSettingsRowActions.swift:91` | Removal failure: `.bordered` Try Again and `.borderless` Cancel | Two chips, Cancel first; message as a status line | 10, 11 | S |
| A24 | `Sources/PacemarkApp/UI/AccountsSettings/AccountsSettingsTile.swift:131`; `Sources/PacemarkApp/UI/BuiltInSignInConfirmation.swift:66`, `:146` | Sign Out and Set Up Again is not marked destructive; it is the default button in both the dialog and the `NSAlert` | `role: .destructive` / `hasDestructiveAction`, Cancel default | 7 | S |
| A25 | `Sources/PacemarkApp/UI/AccountsSettings/AccountsSettingsTile.swift:79` | Couldn't Stop Tracking is an app alert with OK, though the row is still on screen | Status line on the row | 8, 10 | S |
| A26 | `Sources/PacemarkApp/UI/AccountsSettings/AddAccountSourceSheet.swift:242`, `:257` | A whole row is a button whose trailing chip reads "Add" or "Tracked"; clicking a Tracked row stops tracking with no confirmation | Row with an explicit "Track" chip, and "Stop Tracking…" behind a confirmation; chips stay state only | 5 (DESIGN), 7 | M |
| A27 | `Sources/PacemarkApp/UI/AccountsSettings/AddAccountSourceSheet.swift:99` | Sheet errors ("couldn't create") as neutral help | Status line with severity | 10 | S |
| A28 | `Sources/PacemarkApp/UI/Ledger/LedgerAccountRow.swift:635` | Confirm button "Use reset" | "Use Reset" | 12 | S |
| A29 | `Sources/PacemarkApp/UI/Ledger/LedgerAccountRow.swift:346`, `:610`, `:655` | Reset chip style and confirm popover are private to the Ledger row; actionable and inert chips look the same at rest | Promote to `PDSActionChip` + `PDSConfirmPopover`; inert chip has no hover plate | 15 | M |
| A30 | `Sources/PacemarkApp/UI/Ledger/LedgerAccountRow.swift:284` | Recovery overflow uses `.menuStyle(.borderlessButton)`; Settings uses `accountActionsMenuChrome()` | One `pdsOverflowMenu()` | table | S |
| A31 | `Sources/PacemarkApp/UI/ClaudeSetupViews.swift:627`, `Sources/PacemarkApp/UI/CodexSetupViews.swift:348` | "Rather run it yourself?" hand-built twice from a chevron and a hover button | One shared `PDSInlineDisclosure` | 9 | M |
| A32 | `Sources/PacemarkApp/UI/SettingsSidebar.swift:158` | Update available: custom filled button with `.plain` | A primary button style, or a chip | 11, table | S |
| A33 | `Sources/PacemarkApp/UI/Settings/SettingsLedgerChrome.swift:57` | `SettingsLedgerSwitchControl`, a raw switch, has no call sites | Delete it | 1 | S |
| A34 | `Sources/PacemarkApp/UI/SettingsView.swift:139`; `Sources/PacemarkApp/UI/AccountsSettings/AccountsSettingsTile.swift:87` | Remove Key and Remove Account dialogs: *verify* whether Return fires the destructive button | Cancel default | 7 | S |

### Summary

- **34 findings: 29 S, 5 M, 0 L.** A1 is already being fixed in a separate PR.
- **By rule:** single choice by count (A2–A6, A13): 6. Inline errors and status (A9, A15,
  A18, A19, A23, A25, A27): 7. Destructive confirmation (A8, A24, A26, A34): 4. Disclosure
  (A7, A21, A31): 3. Button chrome, placement and case (A10, A12, A16, A20, A28, A30, A32): 7.
  Empty states (A17, A22): 2. Multi-select (A1, A11): 2. Switch or checkbox (A14, A33): 2.
  Reset chip (A29): 1.
- **Missing PDS components** the rules name: `PDSMultiSelectPopover` (in flight), one PDS pop-up,
  `PDSStatusLine`, `PDSEmptyState`, `PDSConfirmPopover`, `PDSActionChip`, `PDSInlineDisclosure`,
  `PDSNumberField`, `PDSSliderRow`, `PDSTimeRange`, `PDSColorWell`, `PDSCheckboxGroup`,
  `PDSSheetFooter`, `pdsOverflowMenu()`. The first six carry most findings; the rest can wait
  for a second call site (rule 2).

### Top five

1. **A1 Notifications › Accounts.** A multi-select in a menu that closes on every click.
   (In flight.)
2. **A8 Forget History.** One click erases the usage history with no confirmation.
3. **A26 Add Source › Existing CLI.** A row that looks like a label stops tracking a login on
   click, with no confirmation, and its "Add"/"Tracked" chips look like metadata.
4. **A3 Refresh every.** A 60-item menu for one number.
5. **A4–A6 Menu Bar › Style.** Segmented controls with 5–7 numeric segments (Icon size, Stroke
   width, Logo scale) that crowd the row and can't be read at a glance.

Close behind: A24 (sign-out reset is the default, unmarked button) and A2 (three pop-up
implementations with different heights).

### Already compliant (for reference)

Form switches (`PDSToggleRow` everywhere except A14), table checkboxes (Popover pane, Warm-up),
the Warm-up time range, pace tolerance sliders with values, native colour wells, Remove Key and
Remove Account confirmations, the Stop Waiting confirmation (Keep Waiting is Cancel), the Add Source
sheet footer order, the import notice checkbox, the popover footer glyph buttons, the status-item
context menu and the menu-bar callout.

---

## 3. Proposed automatic checks

Each check runs over `Sources/PacemarkApp/UI` and `Sources/PacemarkSharedUI` after the existing
string-and-comment masking in `Scripts/check-design-system.sh`, honours
`Scripts/design-system-allowlist.txt`, and skips `PDS.swift`. Checks marked *structural* need the
small brace matcher sketched below; the rest are single regexes in the existing `checks` map.

| Check | Flags | Pattern | Today's hits |
|---|---|---|---|
| `menu-multiselect` (structural) | A `Menu { … }` whose body holds `Toggle(` or `systemName: "checkmark"`; an `NSMenuItem` whose `.state` is set outside a single-choice pop-up | Brace-match each `Menu\s*\{`, search the body; regex `\.state\s*=` | A1 (`SettingsPopUpMenu.swift:76`) |
| `checklist-popup` | The checklist mode of the pop-up | `SettingsPopUpMenu\([^)]*summary:` | A1 |
| `raw-picker` (structural) | A `Picker(` whose modifier chain lacks `.pdsSegmented()`, `.pdsFormPicker()` or `.pdsCellMenu()` | Find the call's closing brace, read the chained `.modifier` lines after it | None today; guards new code |
| `segment-count` (structural) | A `.pdsSegmented()` picker fed by `ForEach` over anything but a literal list of ≤ 4, unless the allowlist names it | Brace-match the picker body; count literal `Text(` children or flag a `ForEach` | A4, A5, A6 (plus the 2-case enums, to allowlist once) |
| `action-menu-choice` (structural) | A `Menu` used with `.pdsCellMenu()` whose items are `Button(`s that set a selection | Brace-match; `Button` bodies calling `set…(` | A13 |
| `raw-switch` | `.toggleStyle(.switch)` outside `PDSToggleRow` | `\.toggleStyle\(\s*\.switch\s*\)` | A14, A33, Accounts header switch (allowlist) |
| `raw-disclosure` | Native `DisclosureGroup(`, or a hand-built chevron toggle | `\bDisclosureGroup\(`; `"chevron\.right"[\s\S]{0,200}rotationEffect` | A7, A31 |
| `link-action` | `.buttonStyle(.link)` (in-app actions are chips; URLs use `Link`) | `\.buttonStyle\(\s*\.link\s*\)` | A10 |
| `bare-button-style` | `.plain`, `.borderless` or `.bordered` on a `Button` | `\.buttonStyle\(\s*\.(plain\|borderless\|bordered)\s*\)` | A12, A16, A20, A21, A23, A32, plus row-sized buttons to allowlist (About rows, IdentityRow, hidden shortcut buttons) |
| `button-title-case` | A literal `Button("…")`, `Label("…", systemImage:)` in a button, or `addButton(withTitle:)` whose second or later word starts lowercase, outside a small-word list (a, an, and, as, at, by, for, in, of, on, or, the, to, with) | Read the raw string literals before masking | A28 |
| `destructive-confirm` | A button with a destructive title or role outside its confirmation flow | Check each button against a confirmation action or its specific presentation binding. Review exceptions by button title. | A8, A24 |
| `nsalert-destructive` | An AppKit button with a destructive title whose own `hasDestructiveAction` flag is unset | Check each button individually. | A24 |
| `help-as-error` | `PDSHelpText(`, `SettingsLedgerHelp(` or `SettingsHelpText(` given a literal that starts with Couldn’t, Can’t, Failed, or contains "paused" | Raw literal inside the call | A9, A18 |
| `click-copy` | UI copy telling the user to click a control | Literal matching `\bClick [A-Z]` | A22 |

Brace matcher sketch (fits in the existing script):

```python
def block(code, start):
    """Return the text between the brace at or after `start` and its partner."""
    i = code.index("{", start)
    depth = 0
    for j in range(i, len(code)):
        depth += {"{": 1, "}": -1}.get(code[j], 0)
        if depth == 0:
            return code[i + 1:j], j
    return code[i + 1:], len(code)
```

`button-title-case`, `destructive-confirm`, `help-as-error` and `click-copy` read string literals,
so they run on the raw source and use the masked source only to skip comments. Land the
checks with the fixes, one rule at a time, and allowlist each documented exception with its
reason in the existing `file|rule|reason` format.

## Approved decisions

1. **A11.** Keep the Applies to choice chips. Allow choice chips for up to four short options.
2. **A3.** Use a number field and stepper for 1–60 minutes. Default to 1 minute when
   there is no saved choice.
3. **A4–A6.** Use sliders with visible values for Icon size, Stroke width and Logo scale.
   Snap to existing steps and update the preview live.
