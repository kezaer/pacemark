# Pacemark behavior

Pacemark shows how much quota you have left and whether you are on pace. This document describes Pacemark's behavior. [PRODUCT.md](PRODUCT.md) records the owner's rules. [DESIGN.md](DESIGN.md) specifies how the interface looks. See [Owner decisions](#owner-decisions) for the resolved upgrade and credential rules.

## Accounts

Track each provider login separately. On a fresh install, Claude and ChatGPT are enabled. Enable X Subscription, Google AI, Copilot or OpenCode in Settings › Accounts. Turning a provider off pauses tracking and removes it from the visible surfaces while preserving its choices. Pacemark adds newly discovered, eligible accounts to the menu bar with blank captions.

- **Existing CLI.** The built-in account uses your normal CLI home. Hide it to stop showing and tracking that row without signing out or deleting anything. Track it again from Accounts. **Make Main** selects the provider's primary account and moves it to the top of the shared account order. When the primary changes, Pacemark refreshes that account.
- **Separate login.** Use **Add Source** to create a Pacemark-owned home for Claude, ChatGPT (Codex CLI), X Subscription through `grok` or OpenCode. Sign in there through the official CLI. Pacemark uses the same home for setup and reads. It supports up to 20 per provider, counting the default. Legacy `cursor-agent`, Antigravity and Copilot have no Pacemark-owned extra login flow. Copilot uses the default CLI's session records.
- **Attached login.** Pacemark discovers T3 Code Codex logins and can attach an existing Codex CLI folder you choose. It canonicalizes paths, avoids a duplicate of the built-in home or an existing attachment, and verifies the directory again before use. Discovery adds eligible signed-in T3 sources, subject to the account limit. Sources disabled or removed in T3 can remain tracked in Pacemark. Unsigned or deferred discoveries can require a tracking choice. **Stop Tracking** remembers the decision. Removing an attached folder detaches it. Pacemark leaves T3 and other borrowed folders intact. Claude has an opt-in T3 source. Antigravity defaults to automatic selection with T3 preferred when found, and lets you choose the system CLI or T3.
- **Names.** Enter an optional name during attachment or rename the account in Accounts. The stored name and menu bar caption are separate. Pacemark can display **Main**, **CLI**, a source name, a folder name or a numbered fallback such as **Account 2**. An unnamed built-in account has no registry name row. An unnamed added or remembered account stores a blank name and an ordinal. A login change mirrors the saved name or a blank value and leaves fallback text to the display. The optional email display uses provider-reported identity. A provider identity or a fallback does not fill the menu bar caption editor. When you edit an unnamed account, the field opens blank with the subdued **Account name** prompt. An entered name uses normal ink.
- **Duplicate logins and changes.** Pacemark folds two display rows together only on a strong identity match. Their home slots stay separate for account management and usage reads. A changed login gets its own reading, name and identity-scoped state. Pacemark rejects a read started before the login changed. A prior identity can appear as a remembered row with its last reading. It never polls, fires reminders or becomes a chosen meter. Hide or forget it in Accounts. Forgetting clears its retained state. Removing a separate login deletes only the Pacemark-owned home after confirmation. Close its Terminal sign-in before removing the account, even if you selected Stop Waiting or started a successor sign-in. A cancelled preparation can clean up only its own script. If removal starts while Pacemark is preparing setup, it cancels preparation and waits for it to finish before deleting the home.

X Subscription uses one card for the Grok Build CLI (`grok`) and Agent CLI (`agent`). Matching official user IDs, plan, allowance windows and reset schedules produce one account row in the Ledger and Accounts, and one chosen meter in the menu bar. The official status can report the same ID as an integer or a string. A missing ID or a different ID keeps the rows separate even when email and usage match. An unnamed shared row uses **Main**. Unnamed separate rows identify their CLI when both are visible.

In Accounts, the shared row lists both CLIs under **Source**. Its actions menu shows each source's status and provides its own refresh, sign-in recovery and stop-tracking actions. **Sign Out and Set Up Again** uses the selected official CLI and its home. A confirmed sign-out remains reachable from Accounts after the source loses its usage reading.

The card uses the **X Subscription** name and X logo for every account, plan and reading state. The plan chip shows the plan reported by the source. Provider and account keys, saved labels, meter choices and ordering stay attached to their sources.

Cards follow the product you pay for. Codex usage appears on the **ChatGPT** card with the OpenAI mark, and Antigravity usage appears on the **Google AI** card with the Gemini mark. Both names apply to every account, plan and reading state. Tools keep their names: the official Codex CLI, Antigravity CLI and `agy`, their sign-in, T3 Code and setup copy, CLI folders and error sentences. Provider IDs, agent report IDs (`codex`, `antigravity`), preference keys and saved choices are unchanged.

A card is named for its brand alone: **Claude**, **ChatGPT**, **X Subscription**, **Google AI**. The subscription tier is a plan chip beside the account name, shown only when the data Pacemark already reads carries it. Claude's chip takes the tier from the usage report or the CLI's startup banner, and otherwise from `oauthAccount.organizationType` in the account file the official CLI keeps for that config home (`claude_max` reads Max), because the current print-mode report names no tier. An unknown type shows no chip. ChatGPT uses the app-server plan, X Subscription the reported tier. Google AI shows its AI-credits balance when above zero. Antigravity's `/usage` and `/credits` answers carry no tier, so Pacemark shows none rather than guess Ultra or Pro. Copilot and OpenCode report no plan to Pacemark, so their cards show no chip.

Upgrading replaces the old Grok and Cursor cards at their earliest saved position. The new card is on if either old card was on. Meter order, captions, account names, visibility and notification choices keep their original source keys. When aliases share a row, the first chosen meter supplies its position, limit and caption. When their accounts diverge, each meter follows the choices saved under its source. A past login stays out of the remembered list while the other source still tracks its verified ID. Either source’s pace exclusion applies to the shared row. A sole working CLI supplies the card. Until a second default source reports usage, the Ledger shows one default row.

Upgrades keep account names and source choices. Pacemark reconciles old default and T3 entries by canonical path and restores a parked user's choices when the same login returns. The name migration removes the old unmarked built-in **Main** from the registry and login mirror. It preserves any tracking evidence established by the old Codex catalog. A later explicit rename to the same text remains a saved name. Weak evidence such as an email is insufficient for merging or remembering a login. See [AccountStorageLifecycleTests](Tests/PacemarkCoreTests/AccountStorageLifecycleTests.swift), [BorrowedHomesTests](Tests/PacemarkCoreTests/BorrowedHomesTests.swift), [CodexRegistryUpgradeTests](Tests/PacemarkCoreTests/CodexRegistryUpgradeTests.swift), [DefaultLoginRecordsTests](Tests/PacemarkCoreTests/DefaultLoginRecordsTests.swift), [DisplayAccountsTests](Tests/PacemarkCoreTests/DisplayAccountsTests.swift) and [RememberedAccountTests](Tests/PacemarkCoreTests/RememberedAccountTests.swift). [P1–P2](PRODUCT.md#the-user-is-the-only-author), [P5, P7, P10](PRODUCT.md#what-the-user-sees), [P13–P15](PRODUCT.md#freshness-and-trust).

## Menu bar meters

The menu bar gives you a reading without opening the popover. **Chosen meters** is the starting mode. Each tracked account gets one selected meter in discovery order within its provider, including an account whose provider is off when discovered. Turning a provider off or losing it temporarily preserves its entries. Hide a meter or restore it with the minus or plus control in Settings › Menu Bar. Hidden meters retain their limit and caption. **Add Main Accounts** restores the main rows when the shown list is empty. The combined strip shows the Pacemark mark when it has no meters.

- The **Chosen meters** strip and Settings preview group meters by provider in card order. Meters within a provider follow the account rows on its card. In Settings › Menu Bar, drag a grip or use its keyboard or VoiceOver actions. A move within a provider reorders the account on the card. A move across providers moves the entire group before or after the target group and updates the cards. The account's selected limit travels with it.
- A meter without a saved limit prefers **Weekly**. Where a provider reports several weekly limits, the overall weekly limit takes precedence, then the first displayed weekly limit. If that limit is missing or unreadable, the meter uses the least remaining readable quota. The Limit column names the quota used by the default. Choose an individual limit or **Runs out first**. Automatic selection ranks the account's eligible windows by projected run-out, then falls back to the least remaining readable quota. If a named limit stops reporting a usable value, the menu identifies it as unavailable and the gauge can use the least remaining readable limit until it returns. For a merged display account, an edit applies to the accounts represented by that row.
- **Tightest only** tries the most constrained live window across enabled accounts. It can pick an account you hid from Chosen meters. With no live candidate, it tries a retained reading with the least quota, then a pending or attention row. The selected list and its order remain saved for switching back.
- **Show labels** defaults on. The editor prompts **Add label**. Type a caption and press Return or leave the field to commit. Pacemark trims surrounding whitespace and keeps up to eight characters. Clear the field to remove the caption. An empty caption leaves the gauge unlabelled. A provider or account name can still identify the source in VoiceOver. Turning the switch off hides captions and editors without clearing saved values.
- At the standard Settings width, the meter table keeps the Label editor on the same row even when a permanent scrollbar takes space. Narrow windows place the editor below the account. The account’s plan chip appears when it fits beside the name.
- **Style** starts at Base icon size, medium label size, semibold label weight, 1.25 pt stroke, 70% mark scale, pace tick on, percentage beside the icon off. **Advanced** contains Label size, Show pace tick, Stroke width, Label weight and Logo scale. Edits under **Style** and **Advanced** apply to the status item and Settings preview as you make them. Available icon sizes depend on the menu bar height. Missing meter limits and icon sizes are derived on read. Saved choices, including Runs out first, keep precedence. The percentage uses the app's **What's left** or **What's used** setting.
- The X Subscription mark is optically scaled to 90% of its fitted size in the gauge, popover and Settings.
- The Gemini mark on the Google AI card is scaled to 106% of its 13-point fit in the popover and Settings, which gives it Claude's ink area, and to 104% of the gauge's fitted size, the median ink area of the Claude and OpenAI silhouettes. On a dark surface the colored mark draws at 85% saturation, which matches Claude's perceived contrast and chroma. The gauge draws its silhouette in the same color as other marks.
- **Combined strip overflow.** Pacemark asks macOS to place the whole strip. After a stable refusal or width shortage, it tries hiding the percentages while keeping all chosen meters, their labels and their order. If the strip still cannot fit, it requests a compact, unlabelled tightest meter. Menu Bar settings reports the shortage. Pacemark retries the full strip when the measured space can fit it, including an exact fit, and waits longer between attempts if macOS still refuses it. When macOS cannot place even the tightest meter, reopen Pacemark from Finder or Spotlight to reach Menu Bar settings. Your meter and style choices stay saved. A signed-out account uses a dotted ring and the menu bar item's accessibility label announces when sign-in is needed.

Upgrades carry forward previous meter selection, within-provider order, explicit limits and badges. When Pacemark reads an older strip that interleaves providers, it groups the meters by the current card order. When a provider had multiple saved meters, their order supplies the initial account order. Accounts absent from that order follow in the prior display order. A legacy shared limit still informs the Ledger's provider priority. The label migration carries a saved badge for the same meter or replays the old shared-mark rule on the pre-upgrade selection. Automatic captions carry forward only in Chosen meters, with labels on, when two shown meters share a provider mark. An account must be the one shown by its saved meter. Hidden and newly discovered accounts get no automatic caption. The label visibility migration reads both old settings. A missing visibility preference without a legacy choice is filled with the same on value the interface already shows.

Pacemark uses one menu bar item. The upgrade from 1.5.0 removes the retired separate-item preference on launch. The combined strip uses the saved selection.

See [MenuBarMeterSelectionTests](Tests/PacemarkCoreTests/MenuBarMeterSelectionTests.swift), [MenuBarMeterMigrationTests](Tests/PacemarkCoreTests/MenuBarMeterMigrationTests.swift), [MenuBarWindowResolverTests](Tests/PacemarkCoreTests/MenuBarWindowResolverTests.swift), [MenuBarOverflowTests](Tests/PacemarkAppTests/MenuBarOverflowTests.swift), [MenuBarFittedColumnsTests](Tests/PacemarkAppTests/MenuBarFittedColumnsTests.swift), [DemoLaunchTokenTests](Tests/PacemarkAppTests/DemoLaunchTokenTests.swift) and [ProductDefaultsTests](Tests/PacemarkCoreTests/ProductDefaultsTests.swift). [P1–P3](PRODUCT.md#the-user-is-the-only-author), [P7–P8, P10](PRODUCT.md#what-the-user-sees).

## Popover

Open the menu bar item to see tracked subscription quotas. The popover starts with a scrollable list of Ledger cards and has no header. Provider marks identify their source. A card can show several accounts and each account's visible limits. One visible quota shares the name line. Two or more get individual rows grouped by a vertical rule. All rows stay open. Settings › Popover › **Windows** controls visibility per account. If every limit is hidden, the row says **Limit hidden** or **Limits hidden**. Its **Color by pace** column chooses which limits take their pace color. An unticked limit always draws its bar and percentage in neutral ink, whatever its pace or remaining quota, and keeps its pace tick. By default only weekly limits are ticked; an account with no weekly limit ticks every limit except its 5-hour one. The menu bar keeps its own colors. Provider capability and plan also affect which limits are available. The Mac Ledger filters Codex Spark. Accounts › Antigravity offers **Show Claude and GPT models**, which starts off.

The Ledger list starts 8 pt below the popover top and 8 pt from each side in both layouts. Provider cards leave 8 pt between account groups and equal 12 pt insets above and below their visible content. Provider logos fit the shared header slot and keep the card's spacing when the artwork changes. The popover draws its own scroll indicator in the shell gutter, including when macOS is set to always show scroll bars. The pinned footer aligns its status ink with the provider marks and account names, and its Quit icon ink with the resets and read-age column. The action plates leave equal 8 pt gaps above and below. Each footer action keeps a 40 pt hit area.

- **Card order.** Drag anywhere on a single-account card to move it. On a multi-account card, drag the header, padding or gap between accounts to move the card. Controls keep their click actions. Release inside the list to save. Escape or release outside cancels. VoiceOver offers **Move Up** and **Move Down**. Accounts settings offers the same provider ordering actions. The menu bar groups follow this order, and moving a group in Menu Bar settings updates the cards. A fresh install follows the default provider order. Upgrades keep the override or recover the prior default order.
- **Account order.** Drag anywhere within an account block on a multi-account card to lift the block with its limits. A merged X Subscription row counts as one account. Read-only chips move with their block. Interactive controls keep their click actions. Drop inside the card to save, or press Escape or drop outside to cancel. The menu bar follows the new row order. Dragging keeps the same primary account.
- **Account line.** Show the account name, provider-reported plan, status and any banked-reset count that fits. Drop the plan ahead of an essential status when space is tight. Fixed terms use complete short alternatives or wrap. Arbitrary names and paths may shorten with the full text in help and VoiceOver. A stale row keeps its last quota in muted ink. Its age replaces the reset countdown where applicable. Missing age or unavailable values leave the corresponding slot blank. The reset chip sits at the end of its pace line.
- **Chip alignment.** Ledger account and API Spend rows align the first metadata chip within each card. The shared column takes the widest name that the rows can accommodate. Long names can shorten to keep that edge, including on spend rows with a Settings action.
- **Summary and layout.** Both summary slots default to **Off**. Choose **Tightest account**, **Next reset** or **API spend** in Settings › Popover. Each choice can appear once. Candidates use eligible visible live readings, and tiles without data are omitted. API Spend can also show as a card. **Two columns** is the default for long lists. The card list scrolls when it outgrows the window, and the footer stays visible. Settings controls count direction. Ledger account names use neutral ink. The former expansion state is discarded. Each account keeps its 32 most recent hidden-window choices, including through partial reads and temporary absences.
- **Footer.** Shows an update age, stale names for up to two accounts when space permits, or a stale count. Setup and sign-in status can take the status line instead. Refresh runs a user-requested pass and reports its progress or outcome. The Refresh arrow spins around the center of its circle during the pass and stays still with Reduce Motion. Settings opens General and Quit exits. Command-R refreshes and Command-comma opens Settings.

See [ProductLedgerLayoutTests](Tests/PacemarkAppTests/ProductLedgerLayoutTests.swift), [LedgerHostedGeometryTests](Tests/PacemarkAppTests/LedgerHostedGeometryTests.swift), [PopoverFooterStatusTests](Tests/PacemarkAppTests/PopoverFooterStatusTests.swift), [PopoverWindowHeightFitTests](Tests/PacemarkAppTests/PopoverWindowHeightFitTests.swift), [SubscriptionProviderOrderTests](Tests/PacemarkCoreTests/SubscriptionProviderOrderTests.swift) and [LedgerRecipeTests](Tests/PacemarkCoreTests/LedgerRecipeTests.swift). [P5–P8, P10–P12](PRODUCT.md#what-the-user-sees), [P17](PRODUCT.md#quality-gates).

## Pace and colors

Compare remaining quota with the amount that would remain at an even rate. Pacemark derives the tick and pace from a live reading with a known duration and future reset. Exactly on the expected mark uses the **Below pace** on-pace color. The default is neutral ink within 7 percentage points, orange above 7 through 15 and red beyond 15. The boundaries are inclusive. Halfway through a cycle, 43–57% left is on pace, with the outside warning limits at 35% and 65%. **What's used** reverses the displayed count and tick without changing the underlying pace judgment.

Settings › Pace links the two sides by default. The user can unlink them, set the two boundaries independently on each side, and choose colors for On pace, Off pace and Far off pace. Each well offers **Neutral (matches menu bar)** beside the custom color picker. Neutral uses the status item's effective appearance in the menu bar, the selected Light bar or Dark bar in the Settings preview and the local appearance elsewhere. Linking uses the Below pace values on both sides and saves the Above pace choices for the next unlink. **Reset to Default** restores the 7- and 15-point limits. **Reset Colors** restores Neutral for On pace, orange for Off pace and red for Far off pace. Both actions link the sides. Neutral is saved as the `neutral` token. Custom sRGB fills apply in both appearances. Small text can fall back to regular ink when its custom color has insufficient contrast. The menu bar has its own pace tick visibility switch.

Without pace evidence, color follows the remaining quota. Above 50% uses the **Below pace** on-pace swatch, orange covers above 15% through 50%, and red covers 15% or less. VoiceOver reads the quota and skips pace. Stale readings and setup use their own muted or neutral presentation. Pacemark saves pace settings after an edit. An upgrade keeps saved limits and swatches, including choices that match the former defaults. Missing values use the current defaults. Upgrades mirror valid old one-sided limits and carry forward legacy swatches. See [UsageMathTests](Tests/PacemarkCoreTests/UsageMathTests.swift), [MenuBarPaceTests](Tests/PacemarkCoreTests/MenuBarPaceTests.swift), [MenuBarPaletteTests](Tests/PacemarkCoreTests/MenuBarPaletteTests.swift), [BrandColorValuesTests](Tests/PacemarkCoreTests/BrandColorValuesTests.swift) and [ProductUpgradeTests](Tests/PacemarkCoreTests/ProductUpgradeTests.swift). [P2](PRODUCT.md#the-user-is-the-only-author), [P5, P11](PRODUCT.md#what-the-user-sees).

## Callouts and notifications

Pacemark shows one short callout at a time under its own menu bar item. A matching visible gauge anchors the alert and gets a highlight. If that gauge or limit is hidden, the callout uses the Pacemark item or leading edge of its combined strip. The fallback text and VoiceOver announcement name the provider and account alongside the limit, such as **Claude (Work): Weekly runs out in about 2h**. Account-level events name the provider and account. Live callouts normally dismiss after eight seconds. Hover pauses the timer, clicking dismisses, and VoiceOver announces the reading and offers **Dismiss Alert**. When the Pacemark item is hidden, delivery waits until it is visible or the alert expires or is withdrawn.

- **Controls.** Settings › Notifications starts with **Allow notifications** on. Sign-out, banked-reset notices, reminders, pace warnings, **Under pace** and praise start on. Turning off the master hides the choices and retains them. **Show Examples** works with delivery off, plays a sequence of about three seconds per example and leaves account and alert history alone. Older versions' saved choices temporarily suspended after system permission denial are restored. First activation fills missing pace switches with their displayed defaults and preserves saved switches.
- **Use-it-up reminders.** Defaults apply to weekly windows and billing periods. The three rules are 3 days at 50% left, 1 day at 25% and 6 hours at 25%. Edit rules and scope in Settings. A qualifying window must be live and have a future reset inside the lead time, with at least the threshold left. A lead that covers the whole known window is ignored. Accounts excluded in Notifications do not get reminders. The evaluator applies provider-specific quota filters, and per-account popover window hiding does not update its scope. The ledger remembers accepted deliveries for the account, window and cycle.
- **Pace coach.** It uses accepted live observations and history for visible windows, excluding rolling windows. The first reading, a new cycle and changed tolerances baseline silently. A very-fast warning needs a confirmed red fast tier, evidence on more than one reading and at least a tenth of the window elapsed. It can fire twice in a cycle, at least one seventh of a cycle apart. A newly exhausted limit can warn once per cycle through 90% elapsed. **Under pace** uses the same confirmation rules on the slow side of the user's tolerance and can fire once per limit per cycle from halfway through. **Back on pace** can follow a red stint that returns to on pace on the same side. The daily caps are three warnings, including under-pace nudges, and two praise callouts. A new read can invalidate a queued alert. Account exclusions in Settings affect eligibility. The ledger still honors older mutes until a confirmed refill. Callouts offer dismissal only.
- **Under pace and reminders.** The nudge yields to a use-it-up reminder already submitted or accepted for the same limit and cycle. Once a nudge is submitted, a reminder for that limit waits for the result. After acceptance it waits until a fresh reading at least an hour later, or one seventh of the window later for short limits. Reminder rules stay available after that interval.
- **Account and reset activity.** A confirmed sign-out after a signed-in reading can produce one callout for the episode. A banked-reset increase can alert after an initial baseline. Separately, the card tracks the last count it revealed so it can animate an increase once. A manual reset and automatic reset outcomes can also produce callouts. A count, sign-out or reset notice is about one account. When a gauge anchors the callout, the short text relies on that gauge to identify the account.

See [MenuBarCalloutTests](Tests/PacemarkAppTests/MenuBarCalloutTests.swift), [NotificationsSettingsPaneTests](Tests/PacemarkAppTests/NotificationsSettingsPaneTests.swift), [NotificationCoordinatorTests](Tests/PacemarkCoreTests/NotificationCoordinatorTests.swift), [UseItUpEvaluatorTests](Tests/PacemarkCoreTests/UseItUpEvaluatorTests.swift), [BankedResetNotificationTests](Tests/PacemarkCoreTests/BankedResetNotificationTests.swift), [PaceCoachRulesTests](Tests/PacemarkCoreTests/PaceCoachRulesTests.swift) and [PaceCoachDeliveryTests](Tests/PacemarkCoreTests/PaceCoachDeliveryTests.swift). [P2](PRODUCT.md#the-user-is-the-only-author), [P9](PRODUCT.md#what-the-user-sees), [P14](PRODUCT.md#freshness-and-trust).

## Freshness, polling and sign-in

Pacemark keeps the last usable reading while it asks for a new one. Fresh install polls every minute. Settings › Accounts › **Refresh every** accepts 1–60 minutes and preserves a saved choice. CLI accounts share their provider's lane. Due accounts take turns, most overdue first. A busy lane can read each account less often than requested, which the Accounts pane explains. Independent reads can run together. Window resets can schedule a read for 30 seconds after the reset. Time asleep does not count toward measured probe time or the effective polling interval. The lane budget ages with elapsed time, so moving the wall clock back cannot bring old probe time back into the budget. Moving the clock back recalculates the next due time so a future attempt timestamp does not stall checks.

- **Fresh, partial and stale.** A partial result preserves the last usable data and its original observation time where applicable, including when a retained limit becomes unavailable after its reset. A transient failure keeps the last reading with its age and schedules a retry. The first quick retry follows about 30 seconds after the failure, followed by backoff up to 30 minutes. Opening the popover, wake and network return can bring stale reads forward within the measured lane budget. Manual refresh remains available and does not overlap another user refresh. Recent continuity data can appear on restart while Pacemark verifies a live reading.
- **Sign-in.** A confirmed absence or sign-out from the provider can ask for **Sign In**, **Reconnect** or the matching setup action. Timeout, network failure, missing capability, denied access and workspace trust have their own states. Antigravity can require a second prompt after being live to confirm sign-out. A human starts the official CLI handoff for the selected home. Pacemark checks that home afterward, can restore an in-progress wait after restart and shows errors or recovery actions when a read fails to establish readiness. If a reading goes stale before the Connected chip appears, the next setup action is available. An older unsupported CLI gets an upgrade path. Each OpenCode Check Now or setup check verifies the CLI version again before reading usage. A confirmed OpenCode workspace without Go completes setup and shows that state. Reopening the popover keeps the built-in OpenCode confirmation available.
- **Antigravity in T3 Code.** Manage sign-in in T3 Code. If Pacemark cannot verify the sign-in, it offers **Open T3 Code** and **Check Now**. It keeps checking on the normal polling schedule. Updates clear legacy T3 sign-out latches so the next read can recover. The Accounts row shows **T3 Code** as the source without the private profile path.
- **Read paths on main.** Claude reads its official usage report. Antigravity checks official no-turn usage and credits. If Pacemark cannot prepare the browser-launch blocker, it skips the read and retries later. Copilot combines local usage records with an allowance from the official CLI's local server. OpenCode uses the official standalone usage operation. Every Codex home (built-in, Pacemark-owned and attached) uses the official app-server for usage, identity and resets. X Subscription reads ACP billing on `grok` where supported, then tries `usage --json`. Pacemark checks `whoami --format json` on either alias where supported. Legacy `cursor-agent` uses its own official usage panel and status. The shared X Subscription pool can include Grok chat usage. These reports have no separate Grok chat or X Premium allowance. Routine polling sends no model prompts.
- **Grok usage fallback.** Either Grok alias can enter fallback when `help usage` exits 2 or succeeds without advertising `--json`, or when `usage --json` exits 1 with the complete diagnostic “grok usage can't show your plan's usage here yet. Run /usage inside grok instead.” Pacemark accepts the CLI's optional `Error:` prefix and normalizes terminal formatting, whitespace and backticks. Other errors retain their original failure outcome. Settings › Accounts › X Subscription offers **Use Grok’s /usage screen as a fallback**, on by default.
- **Grok usage screen.** Pacemark reserves one attempt every 30 minutes per canonical CLI home across relaunches and the developer probe. It runs the CLI in a private empty folder with cross-session memory off. Each keystroke requires the expected current screen after redraws settle. An unfamiliar screen ends the capture. The weekly reading uses only the weekly section, parses complete 12- or 24-hour reset times, and keeps its observation time. A missing reset can still leave a valid percentage. Pacemark records the probe session ID, executable and home before launch. It uses the CLI to delete the session after the process stops and retries pending deletions on startup. Normal quit allows up to two seconds for active cleanup before the app kills its CLI process groups.
- **Grok billing fallback.** After an eligible headless result, Pacemark uses a read-only HTTPS GET to xAI’s CLI billing endpoint only if the usage-screen attempt failed for the current login or the user disabled the usage screen. A cooldown alone does not authorize billing. Grok and Agent share the screen outcome and pair billing reads for the same CLI home and account status. Login changes discard cached outcomes. Pacemark reads the bearer and user ID from the selected CLI home and rejects a mismatch with an available official account ID before requesting billing. Stable versions without an official ID use the selected home's sign-in. Pacemark blocks redirects and never stores or logs the bearer.
- **CLI cleanup.** Probes close their terminal or pipes before terminating their process group. If a child is still exiting at the end of the bounded wait after SIGKILL, a background thread waits for it so the probe can return. See [StdioChildProcessTests](Tests/PacemarkCoreTests/StdioChildProcessTests.swift).

The agent pace report shows retained quota after transient failures and reports a confirmed sign-out as unreadable. Each provider, config home and pool combination appears once. Reports for the same or unverified login in a shared home combine their limits. If the sources report different account IDs, the latest reading represents the home. A long limit still exhausted until a future reset takes priority over a finite pace. The entry dates its oldest reported limit. Antigravity reports both pools and marks an absent pool unreadable. Antigravity readings keep the source that supplied them, and the continuity cache retains reported durations for nonstandard windows. An entry lists `t3_instances`, the sorted IDs of enabled T3 Code provider instances signed in with its home, matched by home path from T3's settings file (Codex shadow or home path, Claude `homePath`, the Antigravity instance folder, and the default login for an instance with no home setting). It lists nothing else about T3, appears on unreadable entries too, and is omitted when no instance matches or T3's settings can't be read. Both Antigravity pool entries carry the same IDs. Reading it starts no provider probe.

See [LaneScheduleTests](Tests/PacemarkCoreTests/LaneScheduleTests.swift), [AccountProbeSchedulerTests](Tests/PacemarkCoreTests/AccountProbeSchedulerTests.swift), [FreshnessStampTests](Tests/PacemarkCoreTests/FreshnessStampTests.swift), [UsageContinuityCacheTests](Tests/PacemarkCoreTests/UsageContinuityCacheTests.swift), [FullRefreshGuardTests](Tests/PacemarkCoreTests/FullRefreshGuardTests.swift), [SetupSessionCoordinatorTests](Tests/PacemarkCoreTests/SetupSessionCoordinatorTests.swift) and [ProviderSetupOutcomeTests](Tests/PacemarkCoreTests/ProviderSetupOutcomeTests.swift). [P13–P15](PRODUCT.md#freshness-and-trust).

## Resets

A scheduled reset describes when a quota window renews. Pacemark displays the countdown or the available reset evidence. Banked credits are separate. A provider count can be shown as a read-only chip. When ChatGPT offers a usable credit and an eligible live limit, click the count and confirm **Use Reset**. The confirmation identifies the account and the source for an attached home. Cancel leaves the credit alone. Each manual use needs its own confirmation. A success requests a new reading and a failed or ineligible attempt shows feedback.

A reported reset shows the same relative countdown across Ledger, Menu Bar settings and usage meters. Hover help includes the local date or day and clock time, and VoiceOver spells out the countdown. Retained readings show the age of the reading. A remembered limit past its reported reset says when it reset and that it has not been read since.

X Subscription uses the cadence named by the official usage report. With no named cadence, the Ledger heads the reading column **Pace** and still counts down to the reported reset. The legacy `cursor-agent` panel keeps each pool’s reset day and uses a monthly pace only when the panel reports a monthly plan.

**Automatic expiring resets** start off. Enable them in Settings › Expiring Resets and choose 1–10 minutes before expiry. The default is 10 minutes. The lead-time migration clamps saved values above 10 minutes to 10. Missing or otherwise invalid values use the 10-minute default. A saved choice within range stays. Built-in, Pacemark-owned and tracked attached Codex homes can participate. Manual redemption requires app-server support (Codex 0.141.0 or later). Targeted automatic redemption requires 0.143.0 or later. Claude and the other providers currently have no verified equivalent.

The Codex table lists every known banked reset expiry, including while automation is off. Each row shows the account name, the local expiry date and time, and the time remaining. The date and countdown columns stay in place as inventory changes. Account groups sort by their earliest known expiry, with undated groups last. Within each group, expiries are soonest first. Hover or use VoiceOver for the full local date and time. A stale reading keeps its known expiries and shows its last-read age under the first account name. **Unknown** means no expiry dates are available and **None** means Codex reported zero banked resets.

Pacemark schedules each expiry by verified login, preflights the login and credit inventory and pins an exact credit and retry key before sending. Duplicate homes for the same login share that event. A missing reply can be reconciled from a fresh inventory. Transient errors retry at one minute and **nothing to reset** at five minutes while time remains. Auth, terminal refusals and unsupported clients stop the event. Wake and clock changes prompt a deadline recheck. At expiry only a read may reconcile an in-flight send. Turning it off publishes revocation before updating the local journal. Completed events are retained for 30 days. Demos and QA use inert reset transports.

See [ManualResetTests](Tests/PacemarkCoreTests/ManualResetTests.swift), [ExpiringResetTests](Tests/PacemarkCoreTests/ExpiringResetTests.swift), [ResetScheduleTests](Tests/PacemarkCoreTests/ResetScheduleTests.swift) and [the reset protocol notes](docs/dev/expiring-resets.md). [P2, P4](PRODUCT.md#the-user-is-the-only-author), [P9, P11](PRODUCT.md#what-the-user-sees), [P15](PRODUCT.md#freshness-and-trust).

## Warm-up

Warm-up spends quota to start an eligible idle window sooner. The master starts off and all limit selections start blank. In Settings › Warm-Up, opt in for the 5-hour or overall weekly Claude or Codex windows or Antigravity's Gemini windows. Named model pools are excluded. Pacemark drops old selections for those pools on load. The schedule defaults to **Any time**. **Set hours** starts at 07:00–23:00 local time, remembers later edits and permits overnight ranges.

Each provider card shows the same table columns. A limit without a reading shows a dimmed dash in place of the checkbox, with an explanation on hover and in VoiceOver.

An eligible window reports 0% used in a live observation at most 15 minutes old. The reset must be absent, elapsed or within 3% of the start of the full window, capped at ten minutes of slack. Pacemark rechecks consent, identity, hours and eligibility before sending. One attempt covers all eligible selected limits for the login. There is at least a 30-minute cooldown and a maximum of four attempts per local day per verified login. Failed and interrupted reservations count. An unreadable ledger pauses the feature. The account row can show its last attempt. A successful send prompts a fresh usage read. The provider determines the actual reset time.

Consent follows the verified Claude or Codex login. Removing the account, stopping tracking or resetting sign-in clears its selections. Antigravity consent belongs to the tracked row because usage has no verified account identity. Other providers and demo, render and test launches have no live sender. See [WarmUpTests](Tests/PacemarkCoreTests/WarmUpTests.swift), [WarmUpCLISenderTests](Tests/PacemarkCoreTests/WarmUpCLISenderTests.swift), [WarmUpCompositionTests](Tests/PacemarkAppTests/WarmUpCompositionTests.swift) and [the transport notes](docs/dev/warm-up.md). [P2, P4](PRODUCT.md#the-user-is-the-only-author), [P15](PRODUCT.md#freshness-and-trust).

## API Spend

Turn on an API Spend provider in Settings and enter a reporting key. Spend starts off for each provider. The selected period starts at **Current month**. OpenAI organization costs, Anthropic organization cost reports and Grok API team billing use the provider's official reporting API. The user can replace or remove the key. Pacemark stores entered keys in the local Keychain under the existing stable service names so an upgrade can still read them. They are separate from subscription sign-in.

The table can be waiting for a key, fetching, live, showing a last reading or asking you to correct a rejected key or missing scope. Refresh is read-only. A retry can keep a total from the same period. Changing the selected period or crossing into a new local month clears the old total from that view. If a fetch is already running when you change periods, Pacemark fetches the latest selection when that fetch finishes. Use Refresh to retry a failed spend read. The legacy Grok Build on-demand row uses the billing cycle its CLI reports and hides a previous total when that cycle reaches its cutoff. A prepaid balance can carry across a period change. Enabled sources can appear together in the API Spend popover card and a user-selected summary tile. See [APISpendPresentationTests](Tests/PacemarkCoreTests/APISpendPresentationTests.swift), [APISpendProviderTests](Tests/PacemarkCoreTests/APISpendProviderTests.swift) and [CredentialStoreTests](Tests/PacemarkCoreTests/CredentialStoreTests.swift). [P1–P2](PRODUCT.md#the-user-is-the-only-author), [P5](PRODUCT.md#what-the-user-sees), [P15](PRODUCT.md#freshness-and-trust).

## Usage history

History supplies the recent-rate hint and the pace coach. A fresh history is empty. Pacemark records live readings for the bound identity, with row-scoped history for OpenCode and Antigravity. It retains the current and previous reset cycles in a local versioned file. It compacts older samples and preserves observation gaps. A changed login gets its own series, and a returning identity can reclaim its prior series. Missing, stale or unverified samples do not invent a usage rate.

Hover over a supported reading for a rate over the last hour for a 5-hour window, 24 hours for weekly, or 7 days for monthly, when there is enough evidence. Otherwise Pacemark can show the average since reset. Removing or forgetting an account can erase its series. Core has a full-history erase operation. The Mac UI does not expose a **Forget History** control. Erasing history does not create a new provider quota cycle. A newer or unreadable history format blocks writes until a full erase. See [UsageHistoryOwnershipTests](Tests/PacemarkCoreTests/UsageHistoryOwnershipTests.swift), [UsageHistoryRecorderTests](Tests/PacemarkCoreTests/UsageHistoryRecorderTests.swift), [UsageHistoryFormatTests](Tests/PacemarkCoreTests/UsageHistoryFormatTests.swift), [UsageHistoryStoreTests](Tests/PacemarkCoreTests/UsageHistoryStoreTests.swift) and [PaceCoachFixRoundTwoTests](Tests/PacemarkCoreTests/PaceCoachFixRoundTwoTests.swift). [P1–P2](PRODUCT.md#the-user-is-the-only-author), [P13, P15](PRODUCT.md#freshness-and-trust).

## Agent access transport

Agent access starts off. Turning it on starts a read-only MCP listener on `127.0.0.1`. The `get_pace` tool and `pacemark pace --json` report cached readings with their observation times and accept an optional provider filter. A query never triggers a refresh. The first successful start saves the port. It tries 47231 first and tries the next nine ports only if earlier ones are occupied. Subsequent starts reuse the saved port and report a conflict if it is occupied. Pacemark restores the switch on launch. Turning it off, quitting, or losing the listener removes the running app’s endpoint file. [P19](PRODUCT.md#quality-gates).

Claude's `main` uses the all-models weekly quota, and its Fable quota appears in `fable`. Other Claude model quotas and Codex model counters are omitted. JSON reports pace as a number rounded to at most two decimal places.

The loopback MCP endpoint supports protocol versions `2025-11-25` and `2025-06-18`. An initialize request supplies the protocol version, client capabilities and client name and version. Pacemark offers its newest version when the requested version is unsupported. The endpoint accepts one JSON-RPC message per request and requires a string or integer ID on requests that expect a response. An unknown tool returns an invalid-params error. A failure reported by a tool appears in the tool result.

The listener stays open through recoverable waits. A startup failure goes to the caller of `start(port:)`. A terminal failure after startup closes the listener and notifies its owner.

The `pacemark pace --json` command runs without starting the app interface or polling. It checks `--provider` against the same provider IDs as `get_pace` and returns exit 64 for an unknown ID before reading the runtime record. It returns exit 69 with instructions to open Pacemark and enable agent access if the listener is unavailable. It expects `serverInfo.name` to be `pacemark` in the initialize response. A different or missing name returns exit 69 before the CLI sends the initialized notification or requests pace data.

## Settings navigation and General

Opening a new Settings window selects **General**. The popover's Settings action, including Command-comma in the popover, selects General even if Settings is open. A plain Settings action brings an already visible window forward on its current pane. Named shortcuts, including menu bar overflow recovery, select their named pane. The sidebar offers General, Accounts, Menu Bar, Pace, Popover, Notifications, Warm-Up, Expiring Resets, API Spend, Agents and About. Picking a pane only changes the current window. The old saved pane setting is cleared on launch.

General leaves **Open at login** off on a fresh install. The switch reflects the macOS login-item status after each change and when you return from System Settings. It shows when the change failed or needs approval. A release build with the updater enabled checks for updates automatically by default. Automatic download and installation on quit is off. Turning off background checks hides the dependent switch and retains its value. **Check for Updates…** starts a manual check. Sparkle owns the preferences and last-check time. About may show the Pacemark icon. See [ProductDefaultsTests](Tests/PacemarkCoreTests/ProductDefaultsTests.swift), [ProductUpgradeTests](Tests/PacemarkCoreTests/ProductUpgradeTests.swift), [StatusItemContextMenuTests](Tests/PacemarkAppTests/StatusItemContextMenuTests.swift) and [SoftwareUpdateControllerTests](Tests/PacemarkAppTests/SoftwareUpdateControllerTests.swift). [P2](PRODUCT.md#the-user-is-the-only-author), [P8, P12](PRODUCT.md#what-the-user-sees), [P16](PRODUCT.md#freshness-and-trust).

**Accounts** ends with **Refresh every** and any effective CLI intervals. **Pace** starts with **Reading a meter**, followed by **Pace tolerance**. **Popover** shows **Preview**, **Limits**, **Summary tiles** and **Account display** in that order.

Settings and About show the release version and build number for published bundles. A source build from the release project placeholder uses the nearest matching version tag and shows a development version such as `1.5.1-dev (8fbaa77)`. Uncommitted changes add `-dirty` to the revision. Development builds skip automatic checks, downloads and installs while keeping saved update preferences. **Check for Updates…** can offer a published release.

`Scripts/pacemark.sh install` checks the staged app's executable and signature before asking the installed app to quit or canceling any staged Sparkle update. It checks for Sparkle again after quit, atomically exchanges the existing app with the new bundle, and backs up the previous app. An interruption during the exchange leaves a bundle at the installed path. The command verifies the installed app's version, build number and development label before reopening it, and reports a failure if Sparkle cannot be stopped or the bundle changes during verification.

## Agent app registration

Connect and Remove check the registration in each tracked home before changing it through the official CLI. Claude uses its legacy registration file when present. Pacemark refuses a Claude config link that points outside its allowed path. Settings flags an outdated address or disabled Pacemark entry and offers Connect to update it. Pacemark checks the result through the official CLI or its registration metadata.

Antigravity Connect uses standalone `agy` and `~/.gemini/config/mcp_config.json` for the system account or a tracked account whose usage home is unknown. For a known T3-managed home, its profile config must resolve to the standalone file. A separate profile shows **Connect Pacemark in T3’s MCP settings.** before Pacemark checks the standalone file. Pacemark refuses symlinks at the standalone config or any of its directories below the user’s home. It verifies the current T3 profile and rechecks the standalone entry’s ownership just before Connect calls `agy`.

Agents checks installed apps and command status when the pane opens, when access turns on, and when the Settings window becomes key while Agents is selected. Leaving the pane cancels discovery and any remaining registration reads once the last requester leaves. New app rows show **Checking…** and offer no registration action until their first status arrives. Pacemark repeats a check if the tracked homes or listener address change during it.

Connect requires the listener to be running and checks that the same listener and target home are still current before each write. Remove stays available for a connected app if the listener cannot start. A failed Connect offers Connect again. A failed Remove keeps Remove available, including when a recheck finds that only some homes still have the entry. If Pacemark tracks no matching account, Settings directs you to Accounts. If a tracked account has no supported configuration, Settings offers manual setup. If you add another tracked home after connecting, Settings reports partial registration. Use Connect again to register the new home. Pacemark leaves a foreign entry named `pacemark` in place.

**Show Setup…** provides separate copy controls for the address and JSON once the listener is running. The command-line tool row shows installation status and any PATH or file conflict that needs attention.

## Demo and QA

A regular launch uses the live account roster. Demo launches use named fixtures or a saved developer capture. They can show multiple accounts, stale and loading states, resets, pace and the same Settings and popover surfaces. Demo and QA use isolated or in-memory preferences, stub provider I/O and have inert warm-ups, redemption, API keys, login registration, imports and updates. Changing a demo option affects the demo. Reopening the real app resumes its own preferences. QA's synthetic account names and sample captions are distinct so a name fallback is detectable. Older captured files load supported versions with documented defaults for missing fields. Capture and replay are separate developer actions.

Each virtual-window QA run owns its display. Poses relaunch the fixture on the connected display. The runner switches scale in place when WindowServer supports it, with at most one connection per scale otherwise. At run exit it stops the fixture and releases the display.

The release smoke verifies launch and native menu bar visibility, then uses Enclosure Bar to click the status item and confirm that the popover opens and closes. The popover resolves its host window when AppKit attaches its view, including when attachment comes after the first SwiftUI update.

Release tooling retries reads after transient network failures and verifies cached appcasts against the current asset digests before allocating a build. It checks the source revision and build stamped in the smoke bundle, signed package and installed app. The release command owns the deadline while the smoke waits for packaging. Publication requires the draft to contain exactly the expected uploaded assets. See the [release guide](docs/RELEASING.md).

See [DemoFixtureTests](Tests/PacemarkCoreTests/DemoFixtureTests.swift), [DemoCaptureTests](Tests/PacemarkCoreTests/DemoCaptureTests.swift), [RealShapeFixtureTests](Tests/PacemarkCoreTests/RealShapeFixtureTests.swift) and [DemoLaunchTokenTests](Tests/PacemarkAppTests/DemoLaunchTokenTests.swift). [P1, P3–P4](PRODUCT.md#the-user-is-the-only-author), [P15–P16](PRODUCT.md#freshness-and-trust).

## Import from the previous app

The shipping Pacemark app checks the previous app's preference domain once. The import migration copies eligible settings and account metadata where Pacemark has no saved value. It can also carry an eligible key that Pacemark does not recognize. Existing choices win. It skips launch-at-login, previous Settings navigation, specified diagnostics, old companion settings, update and OS keys. An empty import still sets the completed marker. Demo and QA skip it.

After an import with values, Pacemark shows a welcome notice. If the previous app is open, choose **Quit Previous App** or **Keep Both**. **Keep Both** remembers the choice. The notice offers **Open Pacemark at login** pre-checked. Closing it applies the choice shown, including when you leave the box checked. This is the one-time P1 exception. The previous app's login item stays registered until you remove it. See [PacemarkImportTests](Tests/PacemarkCoreTests/PacemarkImportTests.swift) and [AccountsSettingsInteractionTests](Tests/PacemarkAppTests/AccountsSettingsInteractionTests.swift). [P2](PRODUCT.md#the-user-is-the-only-author), [P16](PRODUCT.md#freshness-and-trust).

## Owner decisions

- **P2.** Carry a caption only from an exact legacy badge or the old automatic caption proven by the pre-upgrade strip. Keep an explicit current caption and honor an earlier decision to hide labels.
- **P1.** Omit the built-in registry row when there is no name. Save an ordinal for other unnamed accounts. Keep fallback names out of registry writes and login mirrors. Use placeholder ink for the empty Accounts name prompt. A value the user entered can still match a display fallback.
- **P1.** Launch may fill missing label visibility and pace switches with their displayed defaults. The one-time import notice applies its displayed **Open Pacemark at login** choice on close, including the pre-checked default.
- **P2 and P4.** Migrate automatic-reset lead times above 10 minutes to 10. The first-launch importer may copy eligible unknown keys without overwriting Pacemark choices.
- **P9.** A callout anchored to the Pacemark item identifies its provider, account and any applicable limit.
- **P15.** Usage, identity and resets come from official clients. Grok Build alone can use its CLI’s existing sign-in for the read-only billing fallback described above. API Spend keys you enter go only to the official reporting APIs. Pacemark reads only non-secret account and MCP registration fields from Claude's config files. [Read paths](docs/how-it-works.md).

## Stored-state inventory

Each row gives the usual writer for that value. A migration can carry forward a choice already made or a value already seen, or remove an invented value under P2. It cannot invent a new user choice. A `default` writer fills a missing preference with the same value the interface already shows. The source column notes any later user edit or authorized migration. **Absent** means no saved value until the relevant event, and **none** means an empty or missing member in a saved record.

The inventory covers Pacemark-owned preferences, files and Keychain items. Provider clients may write their own files inside account and probe homes. Those schemas belong to the clients. The platform owns login registration, status item positions and native window bookkeeping. Sparkle owns its update store. The table includes the platform and updater settings Pacemark exposes. Developer captures are listed as files because Pacemark owns them. They are snapshots of the settings and readings described above, not a second set of live preferences.

<!-- Stored inventory -->
### Preferences

| Key or field | Type | Fresh default | Writer | Write action or origin |
| --- | --- | --- | --- | --- |
| `accountLayout` | String | standard (Ledger in production) | migration | Read old layout for capture/replay. Shipping popover uses Ledger. |
| `accountTitleInk` | String | neutral | migration | Prior name-ink preference retained for capture/replay. |
| `agentAccess.enabled` | Bool | false | user | Settings › Agents › agent access switch. |
| `agentAccess.port` | Integer | Absent (tries 47231 first) | app-derived | Save the first successful listener port and reuse it on later starts. |
| `alertStyle`, `pacePermissionRow.v1` | Legacy value formerly used by the UI | Absent | migration | Remove obsolete callout presentation state on launch. |
| `antigravityPreviouslyLiveHomes`, `antigravitySignedOutHomes.v1` | [String] of home IDs | Empty | app-derived | Antigravity uses healthy and confirmed signed-out homes to distinguish a transient prompt. |
| `antigravitySignedOut` | Bool | false | app-derived | Antigravity's former sign-out latch for the default client. |
| `antigravitySourcePreference` | Antigravity source string | autoPreferT3 | user | Accounts › Google AI › Usage source |
| `antigravityStoppedClient` | [AntigravityStoppedClient] JSON | Absent | user | Accounts › Google AI › Stop Tracking and resume. Each stopped client includes its app fingerprint. |
| `apiSpendPeriod` | Period string | currentMonth | user | API Spend › Period |
| `appearancePreference` | String | system | user | Legacy appearance preference. Current app appearance follows macOS. |
| `bankedResetAcknowledgements.v1` | JSON entries by account | Empty | app-derived | Record the last banked-reset count the card revealed. A live decrease can lower it. |
| `bankedResetNotificationBaseline.v1`, `paceCoach.v1`, `signOutNotifications.v1`, `useItUpLedger.v1` | Versioned JSON | Empty | app-derived | Track accepted reminder deliveries, banked baselines, sign-out episodes and pace alerts. |
| `bankedResetNotificationsEnabled` | Bool | true | user | Notifications › Banked resets |
| `borrowedCodexHomes.v1` | BorrowedHomeDecisions JSON | Empty | user | Accounts › attach a folder, rename, track, hide or remove a borrowed account. Includes derived discovery bookkeeping. |
| `claudeSignOutRecord.v1`, `probeFailures.v1`, `sessionReliability.v1` | JSON records | Empty | app-derived | Keep bounded diagnostics for sign-out, session health and probe failures. |
| `cliExecutableHint.v1.{executableName}` | String per executable | Absent | app-derived | Validated CLI executable-path hint. Clear after invalidation. |
| `copilotLogin.v1.changedAt` | Date | Absent | app-derived | Copilot records when an earlier login digest changes. |
| `copilotLogin.v1.digest` | String digest | Absent | app-derived | Copilot login-change detection keeps a digest of the observed identity. |
| `defaultLoginRecords.v1` | Versioned JSON | Empty | app-derived | Login continuity, parked readings, remembered rows and crash-safe pending mirrors. User fields are listed below. |
| `expandAccountsHorizontally` | Bool | true | user | Popover › Long lists |
| `grokBuildPrimaryAccount.v1` | AccountKey JSON | Absent | user | Make Main for X Subscription. The migration keeps the former Cursor account as main when Cursor alone was enabled. |
| `grokUsagePanelEnabled` | Bool | true | user | Accounts › X Subscription › Use Grok’s /usage screen as a fallback. |
| `hiddenBuiltInAccounts.v1`, `stoppedCLISources.v1` | [ProviderID] JSON | Empty | user | Accounts › Stop Tracking / Track Account |
| `menuBarAccountBadges.v1` | JSON map from AccountKey to String | Empty | migration | Read previous account badges during menu bar migration or demo replay. |
| `menuBarFillProviders`, `menuBarProviderOrder` | [String] | Empty | migration | Read old meter provider selection or order and carry it into per-account settings. |
| `menuBarFillSource` | String | Absent | migration | Read old meter provider filter and carry its selected list. |
| `menuBarIconStyle` | String | providerIcons | migration | Previous menu bar style, retained for old capture and import compatibility. |
| `menuBarMeters.labels.v1`, `t3.menuBar.accountLabels` | String | Absent | migration | Read legacy labels switch while upgrading the menu bar. Carry the visible on/off choice. |
| `menuBarMeters.separateItems` | Legacy Bool | Absent | migration | Remove the retired 1.5.0 menu bar mode on launch. |
| `menuBarMeters.showLabels` | Bool | true | default | Launch fills the shown default when missing, or carries a saved legacy visibility choice. Menu Bar › Show labels edits it. |
| `menuBarWindowSource`, `menuBarWindowSource.{id.raw}` | String | Weekly fallback | migration | Read old shared or per-provider limit. Carry explicit choices to new meters. |
| `meterFill`, `meterFormat`, `meterShape` | String | micro / chip / event | migration | Former popover meter style retained in preferences and capture/replay. |
| `notificationsEnabled` | Bool | true | user | Notifications › Allow notifications |
| `paceCoachMigration.v1` | Int | Absent | migration | Pace coach activation records the completed one-time switch initialization. |
| `paceColors.{name}` | Hex string | Appearance palette | migration | Read old onPace, offPace and farOffPace swatches and carry those colors. |
| `paceExcludedAccounts.v1` | String set or legacy AccountKey JSON | Absent | migration | Read old coach exclusions and carry them to the verified owner or row. |
| `paceExcludedAccounts.v2` | Set of owner tokens as strings | Empty | user | Notifications › Pace › Accounts. Upgrade carries the eligible prior exclusions. |
| `paceGreenLimit`, `paceYellowLimit` | Int | Absent | migration | Mirror valid saved thresholds. A missing threshold uses the current default. |
| `pacePraiseEnabled`, `paceWarningsEnabled` | Bool | true | default | First pace coach activation fills the displayed on default only when the switch is missing. Notifications › Pace edits it. |
| `paceSettings.v1` | PaceSettings JSON | Linked, 7/15 points, standard palette | user | Pace › Pace tolerance. Upgrade reads the earlier limits and swatches. |
| `paceSwitchesSuspendedByDenial.v1` | [String] | Absent | migration | Restore previously suspended on choices after replacing system notifications. |
| `paceUnderPaceEnabled` | Bool | true | default | Notifications › Pace › Under pace. Missing values use the displayed on default. |
| `pacemark.import.keepBoth` | Bool | false | user | Welcome › Keep Both |
| `pacemark.import.v1` | Bool | Absent | migration | First-launch migration copies eligible keys, including unknown ones, only into missing settings. It records completion even if the import is empty. |
| `pollIntervalMinutes` | Int | 1 minute | user | Accounts › Refresh every |
| `primaryAccounts.v1` | Map from ProviderID to AccountID in JSON | Empty override | user | Accounts › Make Main |
| `providerAccounts.v1` | [PersistedAccount] JSON | Empty, with built-ins resolved on read | user | Accounts › Add Source, rename or remove. Pacemark supplies IDs and ordinals and mirrors previously entered names between logins. |
| `reminderRules.v1` | [ReminderRule] JSON | 3d/50%, 1d/25%, 6h/25% | user | Notifications › edit, add, remove or restore reminder rules |
| `reminderScope.v1` | Set of scope strings in JSON | Weekly and billing period | user | Notifications › Reminders › Applies to |
| `renewalDate.{id.raw}` | Double, Unix seconds | Absent | migration | Retain the old per-provider renewal date for captures and downgrades. |
| `settingsPane` | String | Absent | migration | Remove previous navigation selection so fresh windows start on General. |
| `showAllProviderAccountsInMenuBar` | Bool | true | migration | Read old menu bar account scope when migrating visible meters. |
| `showCodexSparkCountersInApp` | Bool | false | migration | Former Codex Spark setting retained for capture and replay. Shipping Ledger filters Spark. |
| `showMenuBarPercentage` | Bool | false | migration | Former menu bar percentage switch, retained for old capture and import compatibility. |
| `showsAntigravityFiveHourWindows` | Bool | true | migration | Former Antigravity five-hour toggle retained for captures and downgrades. |
| `signOutNotificationsEnabled` | Bool | true | user | Notifications › Sign-out |
| `subscriptionAccountOrder.v1` | Map from provider ID to ordered account keys in JSON | Absent | user | Reorder account rows and meter groups within a provider. Older selections supply the initial order on read. |
| `subscriptionProviderOrder.v1` | [ProviderID] as strings | Empty override | user | Reorder provider cards or menu bar groups. Migration keeps the earlier Grok or Cursor position for X Subscription. |
| `surfaceEnabled.{surface.rawValue}` | Bool per surface | Claude and Codex subscriptions on. Other surfaces off. | user | Accounts › provider switch, or API Spend › source switch. Migration combines the old Grok and Cursor subscription switches. |
| `t3.menuBar.iconSize` | Int | 100 (Base) | user | Menu Bar › Icon size |
| `t3.menuBar.labelWeight` | String | semibold | user | Menu Bar › Advanced › Label weight |
| `t3.menuBar.markScale` | Double | 0.70 | user | Menu Bar › Advanced › Logo scale |
| `t3.menuBar.meters.v1` | MenuBarMeterSelection JSON | Chosen meters | user | Menu Bar › Show, show or hide, reorder within a provider, choose a limit, edit or clear a caption. Discovery appends blank meters. |
| `t3.menuBar.ringLineWidth` | Double | 1.25 pt | user | Menu Bar › Advanced › Stroke width |
| `t3.menuBar.showNumber` | Bool | false | user | Menu Bar › Show percentage next to each icon |
| `t3.menuBar.showPaceTick` | Bool | true | user | Menu Bar › Advanced › Show pace tick |
| `t3.menuBar.textSize` | String | medium | user | Menu Bar › Advanced › Label size |
| `t3.popover.expandedAccounts` | Legacy state | Absent | migration | Remove the old expanded-account state when switching to fully expanded Ledger. |
| `t3.popover.hiddenWindows` | JSON map from AccountKey to [String] | Empty | user | Popover › Windows. Upgrades resolve old account keys and retain their selected windows. |
| `popover.paceColorChoices.v1` | JSON map from AccountKey to [String: Bool] | Absent | user | Popover › Limits › Color by pace. Stores only choices that differ from the default; at most 32 per account. |
| `t3.popover.summarySlot1`, `t3.popover.summarySlot2` | String | off | user | Popover › Summary tiles › First tile / Second tile |
| `t3.showsAntigravityOtherModels` | Bool | false | user | Accounts › Google AI › Show Claude and GPT models |
| `t3.warmUp.ledger.v1` | WarmUpLedger JSON | Empty | app-derived | Record attempt reservations, outcomes and last known warmed cycles. |
| `t3.warmUp.v1` | WarmUpSettings JSON | Off, no selections, Any time | user | Warm-Up › enable, choose windows or edit active hours |
| `t3CodexDiscovery.v1` | [T3CodexHome] JSON | Empty | app-derived | Cache discovered T3 source metadata and whether it was absent, disabled or deferred. |
| `trackedCodexExtras.v1` | Set of AccountID in JSON | Empty | user | Accounts › Track Account for a selected ChatGPT extra |
| `tracksT3Claude.v1` | Bool | false | user | Accounts › Track T3 Code's Claude account |
| `usageContinuitySnapshots.v1` | [LegacyStoredSnapshot] JSON | Absent | migration | Continuity upgrade carries last-known readings and their original times. |
| `usageContinuitySnapshots.v2` | Versioned snapshot JSON | Empty | provider | Retain provider readings for continuity and preserve per-window observation times. |
| `usagePercentageMode` | String | remaining | user | Popover › Percentages |
| `useEmailAsAccountName` | Bool | false | migration | Former account email-display option retained in preferences and capture/replay. |
| `useItUpRemindersEnabled` | Bool | true | user | Notifications › Reminders |

### Fields in stored records

| Key or field | Type | Fresh default | Writer | Write action or origin |
| --- | --- | --- | --- | --- |
| `AccountID.raw`, `ProviderID.raw` | String | No record | app-derived | Stored account, provider or history identifier or format metadata. |
| `AccountIdentity.digest` | String | No record | provider | Derived digest or strength of the identity reported by the selected client. |
| `AccountIdentity.digestVersion` | Int | No record | provider | Derived digest or strength of the identity reported by the selected client. |
| `AccountIdentity.providerID` | ProviderID | No record | provider | Derived digest or strength of the identity reported by the selected client. |
| `AccountIdentity.strength` | Strength | No record | provider | Derived digest or strength of the identity reported by the selected client. |
| `AccountKey.accountID` | AccountID | No record | app-derived | Stored account, provider or history identifier or format metadata. |
| `AccountKey.providerID` | ProviderID | No record | app-derived | Stored account, provider or history identifier or format metadata. |
| `AntigravityStoppedClient.modified` | Date? | None | app-derived | Remember the stopped Antigravity client's local path, version and modification date. |
| `AntigravityStoppedClient.path` | String? | None | app-derived | Remember the stopped Antigravity client's local path, version and modification date. |
| `AntigravityStoppedClient.version` | AntigravityVersion? | None | app-derived | Remember the stopped Antigravity client's local path, version and modification date. |
| `AntigravityVersion.major`, `AntigravityVersion.minor`, `AntigravityVersion.patch` | Int | No record | app-derived | Remember the stopped Antigravity client's local path, version and modification date. |
| `BankedCreditDetails.Credit.expiresAt`, `BankedCreditDetails.Credit.grantedAt` | Date? | None | provider | Retained reading from the provider. |
| `BankedCreditDetails.credits` | [Credit] | None | provider | Retained reading from the provider. |
| `BankedCreditDetails.observedAt` | Date | None | provider | Retained reading from the provider. |
| `BankedResetAcknowledgement.account` | AccountKey | None | app-derived | Track the last banked-reset count revealed in the popover. |
| `BankedResetAcknowledgement.count` | Int | None | app-derived | Track the last banked-reset count revealed in the popover. |
| `BankedResetAcknowledgements.Stored.entries` | [BankedResetAcknowledgement] | None | app-derived | Track the last banked-reset count revealed in the popover. |
| `BankedResetNotificationBaseline.Stored.entries` | [BankedResetNotificationBaselineEntry] | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `BankedResetNotificationBaselineEntry.account`, `SignOutEvent.account`, `UseItUpLedgerEntry.account` | AccountKey | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `BankedResetNotificationBaselineEntry.count` | Int | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `BinRecord.flags`, `BinRecord.polls0`, `BinRecord.polls1`, `HistoryCycle.quantumTenths`, `HistoryCycleSummary.quantumTenths`, `HistoryPlateau.livePolls`, `PlateauRecord.flags`, `PlateauRecord.polls` | UInt8 | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `BinRecord.max0`, `BinRecord.max1`, `BinRecord.min0`, `BinRecord.min1` | UInt8 | No record | provider | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `BorrowedHomeDecisions.ManualHome.addedAt` | Date | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `BorrowedHomeDecisions.ManualHome.awaitsSignIn`, `T3CodexHome.deferredAtCapacity`, `T3CodexHome.hasSignInFile`, `T3CodexHome.requiresTrackingChoice` | Bool? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `BorrowedHomeDecisions.ManualHome.path` | CanonicalHomePath | None | user | Accounts › attach a CLI folder. The path is canonicalized before saving. |
| `BorrowedHomeDecisions.explicitlyTracked` | Set<AccountID>? | Empty | user | Accounts › Track, Stop Tracking or attach a CLI folder. |
| `BorrowedHomeDecisions.hidden` | Set<AccountID> | Empty | user | Accounts › Track, Stop Tracking or attach a CLI folder. |
| `BorrowedHomeDecisions.labels` | [AccountID: String] | Blank | user | Accounts › enter or rename account. Login mirroring carries the identity's prior name. |
| `BorrowedHomeDecisions.manualHomes` | [ManualHome] | Empty | user | Accounts › Track, Stop Tracking or attach a CLI folder. |
| `BorrowedHomeDecisions.menuBarBadges` | [AccountID: String] | Empty | user | Accounts › prior badge editor. The old badge map remains readable for upgraded installs. |
| `BorrowedHomeDecisions.observedDefaultHome` | String? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `BorrowedHomeDecisions.tracksCLIDefaultAlongsideT3` | Bool? | Empty | user | Accounts › Track, Stop Tracking or attach a CLI folder. |
| `CanonicalHomePath.rawPath` | String | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `ClaudePrintAttempts.first` | ClaudePrintStage | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ClaudePrintAttempts.retry` | ClaudePrintStage? | None | app-derived | Local health and diagnostic bookkeeping. |
| `DefaultLoginRecordsCodec.EncodedEnvelope.remembered` | [RememberedAccount] | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `DefaultLoginRecordsCodec.EncodedEnvelope.schemaVersion` | Int | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `DefaultLoginRecordsCodec.EncodedEnvelope.slots` | [SlotRecord] | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `DefaultLoginRecordsCodec.EncodedEnvelope.userNamesOnly` | Bool | No record | migration | Records that implicit built-in fallback names were removed from the slot and pending mirrors. |
| `DemoCapture.Account.acknowledgedBankedResets` | Int? | None | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Account.badge`, `DemoCapture.Account.meterLabel` | String? | None | user | Developer --capture-demo captures the displayed name or saved preference. |
| `DemoCapture.Account.cliVersion`, `DemoCapture.Account.email`, `DemoCapture.Account.plan`, `DemoCapture.Spend.currency`, `DemoCapture.Window.behavior`, `DemoCapture.Window.unresolvedReset` | String? | None | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Account.credits` | Int? | None | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Account.isBuiltIn`, `DemoCapture.Account.isRemembered`, `DemoCapture.Account.mergesBuiltIn`, `DemoCapture.hasT3Antigravity`, `DemoCapture.hasT3Claude` | Bool | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Account.label` | String | No record | user | Developer --capture-demo captures the displayed name or saved preference. |
| `DemoCapture.Account.lastReadOffset` | TimeInterval? | None | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Account.planStatus` | UsageSnapshot.PlanStatus? | None | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Account.provider`, `DemoCapture.Capability.provider` | ProviderID | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Account.readingOffset`, `DemoCapture.Spend.readingOffset`, `DemoCapture.Window.billingDuration`, `DemoCapture.Window.observedOffset`, `DemoCapture.Window.resetOffset`, `DemoCapture.Window.staleOffset`, `DemoCapture.Window.unavailableOffset` | TimeInterval? | None | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Account.source` | Source | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Account.status` | Status | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Account.windows` | [Window] | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Capability.issue` | String? | None | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Capability.kind` | Kind | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Spend.amount` | Double? | None | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Spend.kind` | APISpendKind | No record | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Spend.name`, `DemoCapture.Spend.period`, `DemoCapture.Window.kind` | String | No record | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Spend.provider` | ProviderID | No record | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Spend.status` | Status | No record | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Status.decode._0`, `DemoCapture.Status.needsReauth._0`, `DemoCapture.Status.scopeDenied._0`, `DemoCapture.Status.signedOut._0`, `DemoCapture.Status.transient._0` | String | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Status.setup._0` | ProviderSetupOutcome | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.Window.isLimited` | Bool | No record | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.Window.usedFraction` | Double | No record | provider | Developer capture retains the reading for replay. Reading offsets are relative to capture time. |
| `DemoCapture.accounts` | [Account] | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.capabilities` | [Capability] | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.capturedAt` | Date | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.providerOrder` | [ProviderID] | No record | user | Developer --capture-demo captures the displayed name or saved preference. |
| `DemoCapture.settings` | DemoCaptureSettings | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.spend` | [Spend] | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCapture.version` | Int | No record | app-derived | Developer capture metadata or replay shape. |
| `DemoCaptureSettings.ProviderSettings.menuBarWindow`, `DemoCaptureSettings.accountLayout`, `DemoCaptureSettings.accountTitleInk`, `DemoCaptureSettings.antigravitySourcePreference`, `DemoCaptureSettings.apiSpendPeriod`, `DemoCaptureSettings.appearancePreference`, `DemoCaptureSettings.menuBarIconStyle`, `DemoCaptureSettings.meterFill`, `DemoCaptureSettings.meterFormat`, `DemoCaptureSettings.meterShape`, `DemoCaptureSettings.usagePercentageMode` | String | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.ProviderSettings.provider` | ProviderID | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.ProviderSettings.renewalOffset` | TimeInterval? | None | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.ProviderSettings.windowWasChosen`, `DemoCaptureSettings.expandAccountsHorizontally`, `DemoCaptureSettings.showAllProviderAccountsInMenuBar`, `DemoCaptureSettings.showCodexSparkCountersInApp`, `DemoCaptureSettings.showMenuBarPercentage`, `DemoCaptureSettings.showsAntigravityFiveHourWindows`, `DemoCaptureSettings.tracksT3Claude`, `DemoCaptureSettings.useEmailAsAccountName` | Bool | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.enabledSurfaces` | [UsageSurface] | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.menuBarFillProviders` | [ProviderID]? | None | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.menuBarProviderOrder` | [ProviderID] | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.paceSettings` | PaceSettings | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.pollIntervalMinutes` | Int | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `DemoCaptureSettings.providerSettings` | [ProviderSettings] | No record | user | Developer --capture-demo copies settings. Missing older fields use the defaults of the corresponding preferences. |
| `ExpiringResetEvent.expiry` | Date | None | provider | Official Codex app-server supplies the expiring credit's owner and deadline. |
| `ExpiringResetEvent.owner` | AccountIdentity | None | provider | Official Codex app-server supplies the expiring credit's owner and deadline. |
| `ExpiringResetLedger.State.records` | [ExpiringResetRecord] | No record | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetLedger.State.settings` | ExpiringResetSettings | Off, 10 min lead | user | Expiring Resets › opt in or choose lead time. |
| `ExpiringResetRecord.availableCountAtSend` | Int? | None | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetRecord.completedAt`, `ExpiringResetRecord.eligibilityRetryAt`, `ExpiringResetRecord.lastAttempt`, `ExpiringResetRecord.preflightRetryAt` | Date? | None | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetRecord.creditDigest` | Data? | None | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetRecord.event` | ExpiringResetEvent | No record | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetRecord.idempotencyKey` | UUID | No record | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetRecord.lastSendReply` | SendReply? | None | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetRecord.outcome` | Outcome | No record | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetRecord.stop` | ExpiringResetStop? | None | app-derived | Reset automation journals observed expiry, retry state and completion. |
| `ExpiringResetSettings.isEnabled` | Bool | false | user | Expiring Resets › enable automatic resets. |
| `ExpiringResetSettings.leadTime` | ExpiringResetLeadTime | 10 minutes | user | Expiring Resets › choose 1–10 minutes. The lead-time migration clamps values above 10 to 10 and uses 10 for otherwise invalid values. |
| `GrokUsageProbeState.Session.executable` | String | No record | app-derived | Absolute CLI path used to retry deleting a pending Grok probe session. |
| `GrokUsageProbeState.Session.grokHome` | String? | None | app-derived | Explicit CLI home used to retry deleting a pending Grok probe session. The default home has no override. |
| `HistoryBin.afterGap`, `HistoryCycle.nonMonotone`, `HistoryCycle.sawExhaustion`, `HistoryCycleSummary.nonMonotone`, `HistoryCycleSummary.sawExhaustion`, `HistoryPlateau.afterGap` | Bool | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryBin.livePolls` | UInt16 | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryBin.maxTenths`, `HistoryBin.minTenths`, `HistoryCycleSummary.lastTenths`, `HistoryPlateau.tenths`, `PlateauRecord.tenths` | UInt16 | No record | provider | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.behavior` | WindowBehavior | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.binAnchor`, `UsageHistoryState.lastWakeAt` | Int64? | None | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.deadline`, `HistoryCycleSummary.deadline` | Int64? | None | provider | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.duration`, `HistoryCycleSummary.duration` | Int64 | No record | provider | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.firstObserved`, `HistoryCycleSummary.anchor`, `HistoryCycleSummary.firstObservedAt`, `HistoryCycleSummary.lastObservedAt`, `HistoryPlateau.firstSeen`, `HistoryPlateau.lastSeen` | Int64 | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.maxGapSeconds`, `HistoryCycleSummary.maxGapSeconds`, `PlateauRecord.first`, `PlateauRecord.span` | UInt32 | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.precision` | ResetPrecision | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycle.start`, `HistoryCycleSummary.endedBy`, `HistoryCycleSummary.start` | HistoryCycleStart | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryCycleSummary.checkpoints` | [UInt16] | No record | provider | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryOwner.raw`, `HistorySeries.windowID` | String | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistoryPlateau.limited` | Bool | No record | provider | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistorySeries.bins` | [HistoryBin] | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistorySeries.cycle` | HistoryCycle | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistorySeries.owner` | HistoryOwner | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistorySeries.previous` | HistoryCycleSummary? | None | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `HistorySeries.tail` | [HistoryPlateau] | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `LegacyStoredSnapshot.accountEmail`, `LegacyStoredSnapshot.planLabel`, `LegacyStoredWindow.otherLabel`, `LegacyStoredWindow.resetLabel`, `StoredResetEvidence.reason`, `StoredSnapshot.accountEmail`, `StoredSnapshot.planLabel`, `StoredSnapshot.planStatus`, `StoredWindow.otherLabel`, `StoredWindow.resetLabel`, `StoredWindow.resetTimeZoneIdentifier` | String? | None | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `LegacyStoredSnapshot.capturedAt`, `LegacyStoredWindow.staleObservedAt`, `LegacyStoredWindow.unavailableSince`, `StoredResetEvidence.deadline`, `StoredSnapshot.capturedAt`, `StoredWindow.observedAt`, `StoredWindow.staleObservedAt`, `StoredWindow.unavailableSince` | Date? | None | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `LegacyStoredSnapshot.key`, `StoredSnapshot.key` | AccountKey | No record | app-derived | Stored account, provider or history identifier or format metadata. |
| `LegacyStoredSnapshot.windows` | [LegacyStoredWindow] | No record | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `LegacyStoredWindow.billingPeriodDuration`, `StoredWindow.billingPeriodDuration` | TimeInterval? | None | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `LegacyStoredWindow.kind`, `StoredWindow.kind` | StoredWindowKind | No record | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `LegacyStoredWindow.resetsAt` | Date | No record | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `LegacyStoredWindow.utilization`, `StoredWindow.utilization` | Double | No record | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `Lossy.value` | Value? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `MenuBarMeterSelection.Item.account` | AccountKey | No record | app-derived | Track meter discovery and the account key associated with a selection. |
| `MenuBarMeterSelection.Item.label` | String? | Blank | user | Menu Bar › enter or clear a caption. P2 can carry an exact legacy badge or replay the caption shown by the old shared-mark rule. |
| `MenuBarMeterSelection.Item.window` | MenuBarMeterWindow? | Absent (reads as Weekly) | user | Menu Bar › choose a limit. Discovery leaves it unset. |
| `MenuBarMeterSelection.explicitLabels`, `MenuBarMeterSelection.materializedAutomaticLabels` | Bool? | true | migration | Menu bar upgrade marks the explicit-label and shared-mark migration steps as applied. |
| `MenuBarMeterSelection.hidden`, `MenuBarMeterSelection.items` | [Item] | Empty | user | Menu Bar › move, show or hide a meter. Newly seen accounts append to shown entries. |
| `MenuBarMeterSelection.mode` | Mode | Chosen | user | Menu Bar › Show. |
| `MenuBarMeterSelection.providerOrderOverride` | [ProviderID]? | Absent | migration | Remove the legacy override. The strip uses the current card order. |
| `MenuBarMeterSelection.seenAccounts` | Set<AccountKey>? | None | app-derived | Track meter discovery and the account key associated with a selection. |
| `MenuBarMeterWindow.limit._0` | String | Absent | user | Menu Bar › choose a limit. |
| `PaceColors.overrides` | [Band: Choice] | Neutral on pace; standard warning colors | user | Pace › color wells and Reset Colors. Neutral encodes as neutral and custom colors as sRGB hex. Linking can park prior Above pace choices. |
| `PaceSettings.colors` | PaceColors | Standard palette | user | Pace › color wells and Reset Colors. Saving or linking can park prior Above pace colors. |
| `PaceSettings.linked` | Bool | true | user | Pace › Same on both sides. |
| `PaceSettings.savedAboveColors` | PaceColors? | Standard palette | user | Pace › color wells and Reset Colors. Saving or linking can park prior Above pace colors. |
| `PaceSettings.savedAboveLimits` | PaceTolerance.Limits? | 7 / 15 points | user | Pace › pace tolerance sliders. Linking can park the Above pace values. |
| `PaceSettings.tolerance` | PaceTolerance | 7 / 15 points | user | Pace › pace tolerance sliders. Linking can park the Above pace values. |
| `PaceTolerance.Limits.greenLimit` | Int | 7 points | user | Pace › set the on-pace boundary. |
| `PaceTolerance.Limits.yellowLimit` | Int | 15 points | user | Pace › set the off-pace boundary. |
| `PaceTolerance.above`, `PaceTolerance.below` | Limits | 7 / 15 points | user | Pace › pace tolerance sliders. Linking can park the Above pace values. |
| `ParkedAccount.email`, `RememberedAccount.email`, `RememberedAccount.provisionalEmail` | String? | None | provider | Provider supplies identity, usage or email observed before the slot changed. |
| `ParkedAccount.identity`, `RememberedAccount.identity`, `SlotRecord.binding` | AccountIdentity? | None | provider | Provider supplies identity, usage or email observed before the slot changed. |
| `ParkedAccount.label`, `PendingMirror.label`, `SlotRecord.mirroredLabel` | String? | Blank | user | Mirror a previously entered name for the same login. An empty string clears the name. The first upgrade clears old implicit fallback names. |
| `ParkedAccount.reminders`, `RememberedAccount.reminders` | ParkedReminders | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `ParkedAccount.snapshot`, `RememberedAccount.snapshot` | StoredSnapshot? | None | provider | Provider supplies identity, usage or email observed before the slot changed. |
| `ParkedReminders.bankedAcknowledged` | Int? | None | app-derived | Track the last banked-reset count revealed in the popover. |
| `ParkedReminders.bankedBaseline` | Int? | None | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `ParkedReminders.hiddenPopoverWindows` | [String]? | Empty | user | Popover › Windows. Parked visibility follows the login while away. |
| `ParkedReminders.historyOwner` | HistoryOwner? | None | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `ParkedReminders.signOutNotification` | SignOutNotificationState? | None | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `ParkedReminders.useItUp`, `UseItUpLedger.Stored.entries` | [UseItUpLedgerEntry] | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `PendingMirror.reminders` | ParkedReminders? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `PendingMirror.removesContinuity`, `PersistedAccount.isBuiltIn`, `SlotRecord.continuityRemoved` | Bool | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `PersistedAccount.explicitBuiltInName` | Bool? | None | user | Accounts › rename the built-in account to Main. The marker distinguishes that edit from the old stored fallback. |
| `PersistedAccount.id`, `RememberedAccount.id` | AccountID | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `PersistedAccount.label` | String | Blank | user | Accounts › enter or rename the account. An unnamed account stores blank, and a login mirror carries the verified login's saved name. |
| `PersistedAccount.providerID`, `RememberedAccount.providerID` | ProviderID | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `PersistedAccount.unnamedOrdinal`, `RememberedAccount.unnamedOrdinal` | Int? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `ProbeFailureRecord.Entry.account` | AccountCategory | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureRecord.Entry.provider` | Provider | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureRecord.Entry.stage` | ProbeFailureStage | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureRecord.Entry.timestamp`, `SessionReliabilityRecord.Day.startedAt`, `SessionReliabilityRecord.Observation.at` | Date | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.antigravityFormat._0` | AntigravityFormatStage | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.antigravityTransient._0` | AntigravityTransientCause | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.claudePTYBoot._0` | ClaudePTYBootStage | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.claudePTYBoot.afterPrint`, `ProbeFailureStage.claudePTYPanel.afterPrint`, `ProbeFailureStage.claudePTYPanelMissing.afterPrint` | ClaudePrintAttempts? | None | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.claudePTYPanel._0` | ClaudePTYPanelStage | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.claudePrint._0` | ClaudePrintAttempts | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.codexAppServer._0` | CodexAppServerFailure.Cause | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.discovery._0` | CLIExecutableDiscoveryIssue | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.openCodeFormat._0` | OpenCodeFormatStage | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.openCodeTransient._0` | OpenCodeTransientCause | No record | app-derived | Local health and diagnostic bookkeeping. |
| `ProbeFailureStage.setup._0` | ProviderSetupOutcome | No record | app-derived | Local health and diagnostic bookkeeping. |
| `RememberedAccount.hasAssignedLabel` | Bool? | Blank | user | Accounts › enter or rename account. Login mirroring carries the identity's prior name. |
| `RememberedAccount.isHidden` | Bool | false | user | Accounts › hide or restore a remembered account. |
| `RememberedAccount.label` | String | Blank | user | Accounts › enter or rename account. Login mirroring carries the identity's prior name. |
| `RememberedAccount.lastReadAt`, `SlotRecord.lastAcceptedCapturedAt` | Date? | None | provider | Provider supplies identity, usage or email observed before the slot changed. |
| `ReminderRule.amount` | Int | 3 days / 1 day / 6 hours | user | Notifications › edit or restore the reminder lead time. |
| `ReminderRule.id` | UUID | No record | app-derived | Stable default rule IDs or a new UUID for an added rule. |
| `ReminderRule.threshold` | Int | 50% / 25% / 25% | user | Notifications › edit or restore a reminder's remaining threshold. |
| `ReminderRule.unit` | ReminderLeadUnit | 3 days / 1 day / 6 hours | user | Notifications › edit or restore the reminder lead time. |
| `SessionReliabilityRecord.Day.accounts` | Set<AccountID> | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SessionReliabilityRecord.Day.builtIn`, `SessionReliabilityRecord.Observation.lastKnownLive` | Bool | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SessionReliabilityRecord.Day.liveReadings`, `SessionReliabilityRecord.Day.observations`, `SessionReliabilityRecord.Day.peakTrackedAccounts`, `SessionReliabilityRecord.Day.rejectedAuthTransitions`, `SessionReliabilityRecord.Day.signOutTransitions` | Int | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SessionReliabilityRecord.Day.provider` | ProviderID | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SessionReliabilityRecord.Day.sampledAccountSeconds` | TimeInterval | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SessionReliabilityRecord.Observation.account` | AccountKey | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SessionReliabilityRecord.Stored.days` | [Day] | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SessionReliabilityRecord.Stored.observations` | [Observation] | No record | app-derived | Local health and diagnostic bookkeeping. |
| `SignOutEvent.detectedAt`, `UseItUpLedgerEntry.deadline` | Date | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `SignOutNotificationState.signedOut.episode` | UUID | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `SignOutNotificationState.signedOut.outcome` | ProviderSetupOutcome? | None | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `SignOutRecord.Stored.events` | [SignOutEvent] | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `SignOutRecord.Stored.signedIn` | Set<AccountKey> | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `SlotRecord.historyOwner` | HistoryOwner? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `SlotRecord.key` | AccountKey | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `SlotRecord.parked` | ParkedAccount? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `SlotRecord.pendingMirror` | PendingMirror? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `SlotRecord.phase` | Phase | No record | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `StoredCaps.counts` | [String: Int] | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredCaps.day`, `StoredRecord.Owed.moment`, `StoredRecord.StintDelivery.moment`, `StoredRecord.lifetime`, `StoredRecord.windowID` | String | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredEnvelope.records` | [StoredSnapshot] | None | provider | Retained reading from the provider. |
| `StoredEnvelope.schemaVersion`, `StoredEnvelopeHeader.schemaVersion` | Int | No record | app-derived | Stored account, provider or history identifier or format metadata. |
| `StoredLedger.caps` | Lossy<StoredCaps>? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredLedger.records` | [Lossy<StoredRecord>] | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredLedger.version`, `StoredRecord.cycleIndex`, `StoredTier.rank`, `StoredTierState.Candidate.observations`, `StoredTierState.Stint.peakDeviationTenths`, `StoredTierState.green`, `StoredTierState.yellow` | Int | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.CycleEnd.exhaustionObserved`, `StoredRecord.exhaustedThisCycle`, `StoredRecord.exhaustionArmed`, `StoredTier.fast`, `StoredTierState.Stint.fast`, `StoredTierState.Stint.isBaseline`, `StoredTierState.Stint.reachedRed`, `StoredTierState.exhaustionObserved` | Bool | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.CycleEnd.lastTier`, `StoredTierState.Candidate.tier`, `StoredTierState.confirmed` | StoredTier | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.CycleEnd.start` | UInt8 | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.Mute.cycleIndex` | Int | None | migration | Read a previous per-limit mute and retain it until a confirmed refill. |
| `StoredRecord.Mute.deadline` | Date? | None | migration | Read a previous per-limit mute and retain it until a confirmed refill. |
| `StoredRecord.Mute.mutedAt` | Date | None | migration | Read a previous per-limit mute and retain it until a confirmed refill. |
| `StoredRecord.Owed.evidenceAt`, `StoredRecord.StintDelivery.stintStartedAt`, `StoredRecord.lastEvaluatedAt`, `StoredTierState.Candidate.lastObservedAt`, `StoredTierState.Candidate.since`, `StoredTierState.Stint.startedAt`, `StoredTierState.lastObservedAt` | Date | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.Owed.fast` | Bool? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.Owed.stintStartedAt`, `StoredRecord.cycleDeadline` | Date? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.deliveredInStint` | [StintDelivery] | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.deliveries` | [String: [Date]] | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.duration` | TimeInterval | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.mute` | Mute? | None | migration | Read a previous per-limit mute and retain it until a confirmed refill. |
| `StoredRecord.owed` | [Owed] | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.owner` | HistoryOwner | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.previousCycle` | CycleEnd? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredRecord.tier` | StoredTierState? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredResetEvidence.kind` | Kind | No record | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `StoredSnapshot.antigravitySource` | String? | None | app-derived | System source or hashed T3 instance of the accepted Antigravity reading. |
| `StoredSnapshot.bankedCreditDetails` | BankedCreditDetails? | None | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `StoredSnapshot.bankedResets` | Int? | None | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `StoredSnapshot.identityDigest` | String? | None | app-derived | Stored account, provider or history identifier or format metadata. |
| `StoredSnapshot.identityDigestVersion` | Int? | None | app-derived | Stored account, provider or history identifier or format metadata. |
| `StoredSnapshot.identityStrength` | AccountIdentity.Strength? | None | app-derived | Stored account, provider or history identifier or format metadata. |
| `StoredSnapshot.windows` | [StoredWindow] | No record | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `StoredTierState.Stint.openedGates` | [String] | No record | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredTierState.above` | PaceTolerance.Limits? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredTierState.candidate` | Candidate? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredTierState.stint` | Stint? | None | app-derived | Pace coach evidence, decision or accepted delivery. Lossy values use the wrapped value's wire form. |
| `StoredWindow.declaredDuration` | TimeInterval? | None | provider | Window length in seconds as declared by the source. |
| `StoredWindow.reset` | StoredResetEvidence | No record | provider | Retained usage, plan, email, credits or reset evidence and its original observation time. |
| `T3CodexHome.binaryPath`, `T3CodexHome.displayName` | String? | None | provider | T3 settings supply the source ID, name, canonical path and executable metadata. |
| `T3CodexHome.instanceID` | String | None | provider | T3 settings supply the source ID, name, canonical path and executable metadata. |
| `T3CodexHome.path` | CanonicalHomePath | None | provider | T3 settings supply the source ID, name, canonical path and executable metadata. |
| `T3CodexHome.status` | Status? | None | app-derived | Account discovery, slot identity, numbering, setup or recovery bookkeeping. |
| `UsageHistoryState.generation` | UInt64 | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `UsageHistoryState.series` | [HistorySeriesKey: HistorySeries] | No record | app-derived | Binary history records provider usage and compressed cycle evidence. Starts with an empty series. |
| `UseItUpLedgerEntry.firedKeys` | [String] | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `UseItUpLedgerEntry.windowID` | String | No record | app-derived | Accepted observations, notification baseline, cycle bookkeeping or parked reminder state. |
| `WarmUpFailure.exitedNonZero._0` | Int32 | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.Attempt.account`, `WarmUpLedger.WarmedCycle.account` | AccountKey | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.Attempt.id` | UUID | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.Attempt.identity`, `WarmUpLedger.WarmedCycle.identity` | AccountIdentity? | None | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.Attempt.outcome` | WarmUpOutcome | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.Attempt.startedAt`, `WarmUpLedger.WarmedCycle.resetDeadline` | Date | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.Attempt.startedLimits` | String? | None | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.WarmedCycle.windowID` | String | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.attempts` | [Attempt] | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpLedger.warmedCycles` | [WarmedCycle] | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpOutcome.failed._0` | WarmUpFailure | No record | app-derived | Warm-up attempt reservation, outcome or cycle guard. |
| `WarmUpSettings.ActiveHours.interval.endMinute`, `WarmUpSettings.ActiveHours.interval.startMinute` | Int | None, editor starts at 07:00–23:00 | user | Warm-Up › edit times. The saved interval is reused after selecting Set hours again. |
| `WarmUpSettings.Selection.account` | AccountKey | Empty | user | Warm-Up › choose the account's eligible windows. |
| `WarmUpSettings.Selection.identity` | AccountIdentity? | None | provider | Provider identity digest binds consent to the verified login. |
| `WarmUpSettings.Selection.windowID` | String | Empty | user | Warm-Up › choose the account's eligible windows. |
| `WarmUpSettings.activeHours` | ActiveHours | Any time | user | Warm-Up › switch between Any time and Set hours. |
| `WarmUpSettings.enabled` | Set<Selection> | Empty | user | Warm-Up › choose the account's eligible windows. |
| `WarmUpSettings.isEnabled` | Bool | false | user | Warm-Up › enable Warm-up. |
| `WarmUpSettings.savedInterval` | ActiveHours? | None, editor starts at 07:00–23:00 | user | Warm-Up › edit times. The saved interval is reused after selecting Set hours again. |
| `settings.local.json.remoteControlAtStartup` | Bool | false | app-derived | Claude probe writes the safety opt-out before entering its workspace. |

### Files and directories

| Key or field | Type | Fresh default | Writer | Write action or origin |
| --- | --- | --- | --- | --- |
| `.claude`, `ClaudeProbe`, `Pacemark/AntigravityProbe`, `Pacemark/CursorProbe`, `Pacemark/OpenCodeProbe`, `Setup`, `cache`, `config`, `data`, `state`, `workspace` | Directory | Absent | app-derived | Prepare a CLI workspace, account setup or XDG tree. config, data, cache and state also occur together in OpenCodeProbe. |
| `.lock` | Process lock | Absent | app-derived | Serialize developer captures or Grok probe cooldown reservations in their respective directories. |
| `.pacemark-setup-complete`, `.pacemark-setup-pending`, `.pacemark-{safePathComponent(key)}-setup-complete`, `.pacemark-{safePathComponent(key)}-setup-pending`, `{marker.completedPath}.{generation}`, `{marker.pendingPath}.record.{generation}`, `{marker.pendingPath}.state`, `{marker.pendingPath}.{generation}` | Plain-text handoff marker | Absent | app-derived | Track setup generation, waiting start, purpose, mode, child PID, result or recovery record without credentials. |
| `Accounts`, `{safePathComponent(account.id.raw)}`, `{safePathComponent(account.providerID.raw)}` | Directory | Absent | user | Add Source › Separate login creates the owned account home under Headroom/Accounts. Names here are filesystem identifiers. |
| `AntigravityProbeNoBrowser`, `open` | Temporary directory / shim | Absent | app-derived | Antigravity's browser-blocking shim lives in the system temporary directory. |
| `Headroom`, `Library/Application Support`, `Pacemark` | Directory | Created as needed | app-derived | Base for account, probe or usage-history data in the user's Application Support. |
| `Library/Application Support/Pacemark/DevCapture`, `latest.json`, `previous.json` | Directory / versioned JSON | Absent | user | Developer --capture-demo saves the latest capture in Pacemark/DevCapture and rotates the last one. |
| `Library/Preferences/com.kezaer.pacemark.expiring-resets/pending-disable` | Revocation marker | Absent | app-derived | Write when automatic resets are switched off, then remove once the journal agrees. This marker is under Preferences. |
| `Pacemark/GrokUsageProbe` | Private empty directory | Created as needed | app-derived | Stable workspace for the Grok /usage probe. |
| `Pacemark/GrokUsageProbeState` | Private directory | Created as needed | app-derived | Stores Grok probe cooldowns and pending session records outside the empty workspace. |
| `agent-access.json` | JSON object | Absent | app-derived | Pacemark/agent-access.json. The MCP server URL and app PID for the command line client. Replaced atomically with permissions 0600. |
| `attempts.v1.json` | JSON map from home digest to date | Absent | app-derived | Reserves Grok probe starts across app launches and the developer probe. |
| `expiring-resets.v1.json` | Versioned JSON | Absent | app-derived | Headroom/expiring-resets.v1.json. Stores opt-in and lead time plus scheduled attempts and results. See its fields below. |
| `settings.local.json` | JSON object | Absent | app-derived | Claude probe sets remoteControlAtStartup to false and preserves other existing keys. |
| `usage-history.v1.bin` | PMUH v1 binary | Absent | provider | Pacemark/usage-history.v1.bin. Live readings, compressed series, gaps, reset-cycle summaries and erasure generation. |
| `{id.uuidString}.pending` | Session JSON record | Absent | app-derived | Record a Grok probe session before launch and remove it after verified cleanup. |
| `{temporaryPrefix}{UUID().uuidString}.tmp` | Staging file | Absent | app-derived | Atomically replace the history or expiring-reset journal and clean up interrupted staging files. |

### File suffixes

| Key or field | Type | Fresh default | Writer | Write action or origin |
| --- | --- | --- | --- | --- |
| `disable` | Revocation marker | Absent | app-derived | Fallback sibling for a reset journal without a separately supplied disable-marker path. |
| `lock` | Journal lock | Absent | app-derived | Serialize expiring-reset journal writes. |

### Temporary file prefixes

| Key or field | Type | Fresh default | Writer | Write action or origin |
| --- | --- | --- | --- | --- |
| `.expiring-resets.v1.`, `.usage-history.v1.`, `.{file.lastPathComponent}-` | Temporary basename prefix | Absent | app-derived | Stage the atomic replacement of history, the reset journal or the disable marker. |

### Keychain services

| Key or field | Type | Fresh default | Writer | Write action or origin |
| --- | --- | --- | --- | --- |
| `Headroom Anthropic Admin API Key` | Generic password, UTF-8 | Absent | user | API Spend › save, replace or remove the key. Keychain account anthropic. Device-only when unlocked. |
| `Headroom OpenAI Admin API Key` | Generic password, UTF-8 | Absent | user | API Spend › save, replace or remove the key. Keychain account openAI. Device-only when unlocked. |
| `Headroom xAI Management API Key` | Generic password, UTF-8 | Absent | user | API Spend › save, replace or remove the key. Keychain account xAI. Device-only when unlocked. |

### Platform and update settings

| Key or field | Type | Fresh default | Writer | Write action or origin |
| --- | --- | --- | --- | --- |
| `SMAppService.mainApp` | Login-item registration | Off | user | General › Open at login, or close the one-time import notice to apply the displayed choice. The import notice starts checked. |
| `SUAllowsAutomaticUpdates` | Packaged Bool | true | app-derived | Release bundle allows Sparkle automatic installs. |
| `SUAutomaticallyUpdate` | Bool | false | user | General › Download and install updates automatically, via Sparkle. |
| `SUEnableAutomaticChecks` | Bool | true | user | General › Automatically check for updates, via Sparkle. |
| `Sparkle.lastUpdateCheckDate` | Date? | Absent | app-derived | Sparkle's persisted check timestamp, read directly by General. |
