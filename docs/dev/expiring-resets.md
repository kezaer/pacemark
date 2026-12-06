# Expiring resets

## Codex

The installed Codex CLI 0.172.0 lists `app-server` and its JSON schema generator. Its schema and the [official App Server documentation](https://developers.openai.com/codex/app-server#8-earned-rate-limit-resets-chatgpt) describe `account/rateLimits/read` and `account/rateLimitResetCredit/consume`. The [official TUI](https://github.com/openai/codex/blob/main/codex-rs/tui/src/app/background_requests.rs) uses the same RPC for `/usage` → Redeem reset. The [OpenAI Help Center](https://help.openai.com/en/articles/20001498-how-resets-work-in-codex) describes which limits can be restored and when redemption may be declined.

Read credit details from the official app-server using the account’s existing CLI home. The documented fields include the credit ID, status and Unix expiry in seconds. Send the exact available credit ID and an idempotency key for the expiry event. Reuse the key on retry. Omitting the ID lets the provider pick a credit, so the automatic path always names one. `reset` and `alreadyRedeemed` confirm success. `nothingToReset` and `noCredit` do not confirm that Pacemark used a reset. Generate schemas and use fixtures during development. No live consume request was sent.

Pacemark detects the CLI version from the app-server initialize reply. Targeted redemption requires Codex 0.143.0 or later. Usage reads send `params: null` except for background polls on Codex 0.154.0 or later, where `excludeResetCreditDetails` skips a separate detail lookup. Detailed reads use `params: null` on every version. A prerelease ranks below the corresponding stable release. [Codex 0.154 read schema](https://raw.githubusercontent.com/openai/codex/rust-v0.154.0/codex-rs/app-server-protocol/schema/json/v2/NullableGetAccountRateLimitsParams.json).

## Claude and Fable

Anthropic grants five-hour, weekly and Fable limit resets. The offer can show an expiry in Claude Settings → Usage and can be redeemed from the web, desktop and mobile clients. The terminal CLI’s ordinary `/usage` output did not expose grant expiries in Pacemark’s observed Claude Code 2.1.332 print and PTY reports. The installed CLI inspection did find an interactive `/limit-reset` chooser and conditional limit-hit messages. Those surfaces show grouped eligible offers or a first expiry, and are separate from the official usage report. There is no verified noninteractive CLI path that supplies exact eligible grants and safe redemption. Claude and Fable are unsupported in Pacemark. [Limit resets](https://support.claude.com/en/articles/17007452-what-is-a-limit-reset), [Fable launch offers](https://support.claude.com/en/articles/17506494-claude-fable-5-2-launch-offers), [Claude Code commands](https://code.claude.com/docs/en/commands).

| Project | Where the date comes from |
| --- | --- |
| [CodexBar](https://github.com/steipete/CodexBar/blob/main/docs/claude.md) | Its menu and its own CLI show saved reset credit expiry from `cedar_ember` on the OAuth usage response or the private web usage response authenticated by session cookie. Its Claude CLI source does not supply those credits. |
| [ClaudeBar](https://github.com/tddworks/ClaudeBar/blob/main/docs/providers/claude/design.md) | Its API mode uses Claude Code’s OAuth credential to query `cedar_ember` and shows separate Fable and other reset counts. It does not read the grant deadlines. Its default Claude CLI mode lacks these details. |
| [TeamClaude](https://github.com/KarpelesLab/teamclaude/blob/master/docs/accounts.md#claude-banked-usage-limit-resets) | Its OAuth quota probe decodes `cedar_ember` grants and separates Fable from other grants. The dashboard and terminal surfaces show expiry. |
| [ccusage](https://github.com/ccusage/ccusage) and [Claude Usage Tracker](https://github.com/hamed-elfayome/Claude-Usage-Tracker) | The former reports local token usage. The latter documents recurring usage-limit reset times. Neither project’s documentation establishes banked-reset expiry. |

Pacemark keeps its Claude login and usage boundary at the official CLI. The OAuth, cookie and private web requests above are excluded. The other Pacemark providers do not currently have a verified official banked-reset read and consume pair in their existing integrations.

## Pacemark behavior

The release app starts with automatic resets off. Opt-in covers enabled Codex subscriptions using the built-in home, a Pacemark-owned home, an attached folder or a T3 Code home. A login marked “Off in T3 Code” remains eligible while Pacemark tracks it. The Settings table lists the account, local expiry and countdown for each known banked reset, whether automation is on or off. Account groups sort by their earliest known expiry and each group lists its earliest expiry first. Duplicate credits at the same deadline each get a row and share one scheduled event. Settings reads the existing credit inventory. Manual resets from the popover still require confirmation for each use. Demo and QA builds use in-memory settings and never start the redemption transport.

Choose a lead time from 1 to 10 minutes before expiry. The default is 10 minutes. Saved choices of 15 or 30 minutes and invalid values load as 10 minutes. A saved 5-minute lead stays at 5 minutes.

The app schedules each observed expiry independently by strong account identity. A built-in home and a T3 Code home for the same login share the journal event and retry key for that expiry. Attached resets use the same `CODEX_HOME` and executable selection as usage reads and manual resets. Pacemark rechecks the canonical directory before launching the app-server. Before each send, the official app-server reports the signed-in account and current credits. The local journal records the attempt and pins the credit immediately before a single pipe write. Retries keep the same credit and idempotency key. An earlier credit in backoff cannot hold up a later expiry.

If a consume reply is lost or times out, a fresh inventory can confirm redemption. While that send remains unconfirmed, a missing pinned credit and a lower available count before its deadline also count as confirmation when the full inventory was reported. Count-only replies prompt a fresh read on the next retry. If Codex definitively declined the last send, any later redemption or confirmed disappearance closes the record quietly. After success, Pacemark clears cached details and requests usage for the visible account row. Authentication, unsupported clients and terminal refusals stop that expiry. Network failures, timeouts and server overload retry every minute while time remains. `nothingToReset` keeps the credit pinned and retries every five minutes until expiry, since a limit may become eligible later.

The app rechecks deadlines on wake and when the system clock changes. A one-minute lead leaves time for about one redemption attempt. At expiry, Pacemark stops sending consume requests and can check a submitted request's outcome with a read-only inventory call. A completed credit record is retained for 30 days in the local journal, which is readable only by the current user.

Turning automation off publishes a local revocation in Preferences before updating the journal. Every instance checks it before sending. If the journal is temporarily unwritable, the app continues retrying the off write on a monotonic timer and clears the revocation only after the journal records the setting.

Run the Settings pass at both virtual-display scales. Each run keeps one display connection for light and dark and captures two T3 Code accounts with six resets in total, 14 resets, stale and unknown inventory, automation off and the empty pane. Accessibility checks verify the account groups, expiry order, exact date and time, and last-read age. The few, many and stale poses also check that both edges of each time column stay aligned across data and appearances. All reset data is synthetic.

```sh
Scripts/build-app.sh demo
for scale in 1 2; do
    PACEMARK_QA_DISPLAY_SCALE="$scale" PACEMARK_QA_SOURCE_APP="$PWD/Pacemark Demo.app" \
        Scripts/qa/ui-pass.sh ".build/qa-expiring-resets-$scale" --expiring-resets
done
```
