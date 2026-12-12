# Pacemark product brief

Pacemark answers one question from the Mac menu bar in a few seconds: **how much room do I have left on each AI subscription, and am I on pace?** It reads usage through official clients and Grok’s legacy CLI billing endpoint, shows every provider as a peer, and never exposes credentials.

**Users.** People who pay for one or more AI subscriptions (Claude, ChatGPT, X Subscription, Google AI, Copilot, OpenCode), often several accounts each, and want to spend them evenly over each limit window.

**Not in scope.** Widgets, an iPhone app, a web dashboard, editing provider settings, and any sign-in that bypasses the official client.

**Personality.** Quiet, precise, native. Data first; no decoration that competes with the numbers. Visual rules live in [DESIGN.md](DESIGN.md).

## Product rules

Each rule is a decision the owner made. Every rule has at least one test whose name or comment contains its ID (for example `// P3`), and `Scripts/check-product-rules.sh` fails when a rule has none. Changing a rule needs the owner's decision first, and the rule, its tests and `Tests/Fixtures/product-defaults.json` change in the same PR.

### The user is the only author
- **P1 User choices stay theirs.** A newly discovered account is added to the menu bar; nothing else is added automatically. A missing menu bar limit or icon size reads as Weekly or Base, respectively. An unnamed account may display a fallback such as “Main” or “Account 2.” These fallbacks are display-only. Pacemark may fill a missing preference with the same default it would already show. Exception: the one-time import notice offers Open Pacemark at login pre-checked; closing it applies the choice shown.
- **P2 Upgrades preserve user choices.** A migration may carry forward a value the user saw once, or remove a value Pacemark had invented; it never adds a new one and never resets a setting. An old menu bar caption can carry forward when a saved badge identifies the exact account or the old shared-mark rule would have shown that caption on the pre-upgrade selection. When a supported range shrinks, a saved value outside it may clamp to the new limit. Upgrading from 1.5.0 clears the retired separate-item switch and keeps the saved meter choices for the combined item.
- **P3 Menu bar labels are only what the user typed.** Blank means no caption. The Settings field prompts "Add label". Up to eight characters.
- **P4 Spending quota needs explicit consent.** Warm-ups and automatic resets are off until the user turns them on. Automatic resets fire 1–10 minutes before expiry (user-chosen), with retries until expiry.

### What the user sees
- **P5 Every provider looks and behaves the same.** One quota is one line; several quotas are rows grouped by the vertical line. No provider-specific layout.
  Pace tolerance starts linked on both sides. Neutral ink means within 7 percentage points of even use, orange means up to 15 points, and red means farther off pace.
- **P6 Everything is visible.** No expanding or collapsing rows in the popover; every account and window shown in the popover is always shown in full.
- **P7 Fixed labels never truncate.** They use a defined shorter label when needed. Arbitrary user strings, such as names, emails and paths, may shorten only with the full text on hover and to VoiceOver.
- **P8 Marks identify their source.** No generic Pacemark logo in the popover (the popover has no header) or as a stand-in for a provider. Provider marks identify providers, and About may show the app icon.
- **P9 Alerts are Pacemark callouts only and name the one meter they are about.** When that meter isn’t in the menu bar, the callout anchors to a visible Pacemark item. Its text names the provider and account as well as the limit, when the alert concerns a limit.
  The Under pace switch starts on and covers limits that are far below pace at least halfway through a cycle.
- **P10 Cards and meter groups share one provider order.** Reorder providers in the popover, Accounts settings or Menu Bar settings. The menu bar keeps each provider’s chosen meters together, in the order the user sets within that provider.
- **P11 The reset chip sits at the edge of its pace line**, on every provider and row type.
- **P12 Settings opens on General.**

### Freshness and trust
- **P13 Readings stay fresh without the user.** Stale readings retry on their own (popover open, wake, network return); a manual refresh is never required to recover.
- **P14 Signed out means signed out.** A confirmed client sign-out or a missing or rejected credential on Grok’s legacy billing path asks the user to sign in. A slow or failed read is shown as a retry, not a sign-out. Sign-in happens in the official CLI, started from a button.
- **P15 Keep sign-in credentials with the official clients.** The sole exception is stable Grok when ACP billing is unavailable and the CLI explicitly rejects headless usage. Pacemark uses the selected Grok home's sign-in only for a read-only HTTPS request to xAI's CLI billing endpoint, blocks redirects and keeps the bearer out of logs and storage. API keys the user enters for spend reporting are stored in Pacemark's Keychain and sent only to that provider's official reporting API. Non-secret client metadata (e.g. `~/.claude.json` account fields) may be read for identity.
- **P16 The app is called Pacemark everywhere.** No Headroom names in anything a user can see, and no widget or mobile references. Legacy storage identifiers and attribution may keep the old name.

### Quality gates
- **P17 Layout is measured, not eyeballed.** Card and popover insets are equal optically on all sides (cap top, baseline, visible box edge), verified at 1x and 2x.
- **P18 Main is green.** The Swift package and Mac app checks pass on the commit that advances main. Fix a red check before merging.
- **P19 Agent access is read-only, local only and off by default.**
