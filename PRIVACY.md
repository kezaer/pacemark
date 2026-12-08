# Pacemark privacy

Usage checks run on your Mac. Pacemark has no analytics service.

Pacemark never reads or reuses a sign-in credential written by a provider's client. Usage, identity and resets come from the official clients. API keys the user enters for spend reporting are stored in Pacemark's Keychain and sent only to that provider's official reporting API. Account identity may be read from non-secret client metadata (e.g. ~/.claude.json account fields).

Copilot session logs can contain prompts and tool output. Pacemark decodes usage records and keeps no conversation text. Opting into subscription warm-up lets the official client send a short message that spends quota.

Opting into Expiring Resets lets the official Codex app-server redeem one banked reset per known expiry. The local attempt journal keeps expiry and activity times, account and credit digests, and random retry keys so the app can avoid duplicate redemptions across restarts.

Pacemark keeps the last 50 subscription check failures in local app preferences. Each entry records the time, provider, built-in or extra account category, and failure stage. The app binary’s `--dump-failures` command reads that record. Optional feedback includes counts by failure stage.

Agent access is off by default. When enabled, it lets local programs read cached quota pace over `127.0.0.1` without a token. Responses can include user-supplied account labels, config-home paths, usage, and reset and observation times. Pacemark omits email addresses, credentials and raw provider output. A private runtime file contains the endpoint and app PID so the `pacemark` command can find the listener. Pacemark changes agent registrations only when you choose Connect or Remove in Settings.

Account labels, readings and preferences stay on the Mac. Pacemark also keeps a short usage history on the Mac: each limit's percentage over time, for the current and previous reset cycle, in `~/Library/Application Support/Pacemark/usage-history.v1.bin`, readable only by your user. It holds numbers and times under random tokens (or, for OpenCode and Antigravity, a digest of the row), never labels, emails or account IDs, but the times can reveal when you work. It never leaves the Mac and is not included in feedback, diagnostics or development captures. Removing an account, or a remembered account, erases that account's history. Pace notifications are decided on the Mac from the same readings; what was sent, muted and owed is kept in Pacemark's preferences under the same tokens. A banner names the provider, the limit and, when several accounts show, the label you gave the account, so a label such as an email address can appear on the Lock Screen like the existing reminders. A banner's actions carry only tokens, window names and cycle numbers. Local development captures can include account names and usage. Review them before sharing. See [how each provider is read](docs/how-it-works.md).
