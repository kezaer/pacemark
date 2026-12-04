# Pacemark product brief

Pacemark answers one question from the Mac menu bar in a few seconds: **how much room do I have left on each AI subscription, and am I on pace?** It reads usage from each provider's official client, shows every provider as a peer, and never exposes credentials.

**Users.** People who pay for one or more AI subscriptions (Claude, Codex, Grok, Cursor, Antigravity, Copilot, OpenCode), often several accounts each, and want to spend them evenly over each limit window.

**Not in scope.** Widgets, an iPhone app, a web dashboard, editing provider settings, and any sign-in that bypasses the official client.

**Personality.** Quiet, precise, native. Data first; no decoration that competes with the numbers. Visual rules live in [DESIGN.md](DESIGN.md).

## Product rules

Each rule is a decision the owner made. Every rule has at least one test whose name or comment contains its ID (for example `// P3`), and `Scripts/check-product-rules.sh` fails when a rule has none. Changing a rule needs the owner's decision first, and the rule, its tests and `Tests/Fixtures/product-defaults.json` change in the same PR.

### The user is the only author
- **P1 Nothing appears that the user didn't choose.** Pacemark never invents user-visible content or preferences: no automatic labels, names, selections, "chosen" marks, hidden/shown changes or new options. A blank field stays blank.
- **P2 Upgrades only keep what the user already saw.** A migration may carry an existing visible value forward once; it never adds one, and it never resets a setting (an account, a provider, a toggle) on build, launch or update.
- **P3 Menu bar labels are only what the user typed.** Blank means no caption. The Settings field prompts "Add label". Up to eight characters.
- **P4 Spending quota needs explicit consent.** Warm-ups and automatic resets are off until the user turns them on. Automatic resets fire 1–10 minutes before expiry (user-chosen), with retries until expiry.

### What the user sees
- **P5 Every provider looks and behaves the same.** One quota is one line; several quotas are rows grouped by the vertical line. No provider-specific layout.
- **P6 Everything is visible.** No expanding or collapsing rows in the popover; every account and window shown in the popover is always shown in full.
- **P7 Text never truncates mid-word.** Labels, headers, names and statuses fit at every supported width, or use a shorter defined label.
- **P8 Pacemark's own mark only where it identifies Pacemark.** No logo in the popover header (the name and live provider count only) or in Settings panes. Alerts show the provider's meter, never a generic logo.
- **P9 Alerts are Pacemark callouts only**, pointing at the one meter they are about, short ("Weekly out in about 1d 22h"). No macOS Notification Center banners.
- **P10 Card order and meter order are separate.** Cards are reordered by dragging in the popover; menu bar meters are ordered in Settings › Menu Bar. Moving one never moves the other.
- **P11 The reset chip sits at the edge of its pace line**, on every provider and row type.
- **P12 Settings opens on General.**

### Freshness and trust
- **P13 Readings stay fresh without the user.** Stale readings retry on their own (popover open, wake, network return); a manual refresh is never required to recover.
- **P14 Signed out means signed out.** Only a confirmed sign-out from the official client asks the user to sign in; a slow or failed read is shown as a retry, not a sign-out. Sign-in happens in the official CLI, started from a button.
- **P15 Credentials are never read or reused.** Claude usage comes only from the official CLI's usage report. See AGENTS.md for every provider's read path.
- **P16 The app is called Pacemark everywhere.** No Headroom names, no widget or mobile references.

### Quality gates
- **P17 Layout is measured, not eyeballed.** Card and popover insets are equal optically on all sides (cap top, baseline, visible box edge), verified at 1x and 2x.
- **P18 Main is green.** Local CI and hosted CI pass before every merge; a red check is fixed immediately.
