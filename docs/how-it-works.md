# How Pacemark reads your usage

You sign in through the provider’s official client. Pacemark never reads or reuses a sign-in
credential written by that client except for the last-resort Grok Build billing read. Routine polling sends no model prompts and spends no
allowance. API spend reporting uses separate keys you add to Pacemark.

## Per provider

- **Claude** reads the 5-hour and weekly windows (and per-model weekly limits, such as Fable)
  from the official `claude` CLI's `/usage` report. Recent CLIs print it with
  `claude -p "/usage"`; older ones get the interactive panel in a pseudo-terminal. Both are a
  free status fetch with the official reset windows. For account labels and duplicate-login
  detection, Pacemark reads the email, account UUID and organization UUID from the CLI's
  `.claude.json` account metadata.
- **ChatGPT** (Codex) uses the official `codex app-server` for the built-in login, separate
  Pacemark logins and attached folders. It reads account status, usage windows and banked
  reset details. When the client confirms sign-out, the sign-in action opens the official
  `codex login` flow for that home. Manual resets require confirmation, and automatic
  redemption runs only when you enable Expiring Resets.
- **X Subscription** reads an official report from the Grok Build CLI (`grok`) or Agent CLI
  (`agent`). The `grok` path tries ACP billing before `usage --json`. If structured
  usage is unavailable, the Grok CLI can report its weekly limit through `/usage` in a
  private Pacemark workspace. Pacemark deletes the temporary session through the CLI.
  The final fallback is a read-only GET to xAI’s own CLI billing endpoint with the
  selected Grok home’s existing sign-in. Redirects are blocked. Pacemark never stores or logs
  the bearer. Pacemark checks signed-in identity
  with `whoami --format json` where available. A numeric or string `userInfo.userId`
  identifies the login. The legacy `cursor-agent` path uses its official `/usage` panel
  and `status --format json`. Reports with the same verified user ID and allowance
  share one account row. Accounts keeps independent controls for each CLI home.
  The card uses the X Subscription name and X logo for every plan. Plan chips show the tier
  the source reports. A shared allowance can include Grok chat usage.
  See [the evidence Pacemark requires](../BEHAVIOR.md#accounts).
- **Google AI** (Antigravity) is off by default; turn it on in Settings → Accounts. The official `agy` CLI
  1.5.9 or newer reports the Gemini and Claude & GPT quota pools, each with 5-hour and weekly
  windows, plus any AI-credits balance. Pacemark reads only `/usage` and `/credits` and checks
  that each answer used no model turn or tokens. “Show 5-hour windows” in Settings → Appearance
  applies across the popover, menu bar and reminders. A signed-out read opens no
  sign-in page. For the system login, the first background sign-in prompt after a healthy read
  is treated as a transient failure. A second prompt confirms sign-out. **Sign In** opens the
  official CLI in Terminal, and Pacemark checks the same home when the CLI exits.
  For T3 Code, a missing sign-in file or failed authentication check means Pacemark
  could not verify sign-in. Manage that login in T3 Code and use **Check Now** to re-read it.
  Automatic source selection uses the system CLI only when Pacemark cannot discover a T3
  source. Choosing T3 Code explicitly keeps using that source until you change the setting.
  Antigravity's system setup handoff only signs in, so its Accounts menu offers
  Stop Tracking for the source. The CLI starts configured MCP servers and writes
  its own local logs during checks.
  Pacemark reads no Antigravity credential or Keychain item. These are Antigravity allowances,
  not Gemini app, Gemini CLI or Gemini API usage.
- **GitHub Copilot** is off by default; turn it on in Settings → Accounts. It shows one monthly
  AI credit meter for the account signed in to the official `copilot` CLI. Pacemark asks the
  CLI's local server for the monthly allowance (no prompt, no session, no credits spent) and
  scans the CLI's session logs under `~/.copilot/session-state/` for usage records. Those logs
  also hold your prompts and tool output: Pacemark decodes only the usage records and keeps no
  prompt or tool content. It never reads a Copilot or `gh` token. The logs advance only when
  the CLI runs, so a reading more than 15 minutes old shows as last known with its age, and use
  from VS Code or github.com appears only once the CLI next records it; until then the meter can
  show more room left than you have.
- **OpenCode** is off by default; turn it on in Settings → Accounts. It shows the OpenCode Go
  5-hour, weekly and monthly windows for each Console account signed in to the official
  `opencode` CLI, version 2.2 or newer. Pacemark runs the CLI's own usage read
  (`opencode api --standalone experimental.usage.limits`); the CLI makes the request, and
  Pacemark never reads an OpenCode credential, calls OpenCode itself or sends a model request. A
  window OpenCode reports as limited reads as fully used. A workspace without a Go plan says so.
  An OpenCode 1.x install shows **About OpenCode 2** instead: moving to 2.x is a one-way upgrade
  of your OpenCode data, so Pacemark never runs the read on 1.x and leaves the upgrade to you.
- **API spend** is optional and off by default. Settings → API Spend accepts a dedicated
  OpenAI or Anthropic admin key, or a Grok management key. Pacemark stores these keys in its
  own macOS Keychain items and sends them only to the corresponding official cost or billing
  API.

## Multiple accounts

Pacemark shows any number of Claude, ChatGPT, X Subscription and OpenCode subscriptions side by side,
tested up to 20 per provider. Each account refreshes on its own schedule, so one slow read
delays the others by at most one read, and Settings › Accounts shows when a provider's accounts
run slower than the interval you chose.

The built-in account uses the CLI's normal `~/.claude`, `~/.codex`, `~/.grok` or
`~/.local/share/opencode` home, so existing installs need no setup. Additional accounts use
Pacemark-owned, owner-only config homes selected with `CLAUDE_CONFIG_DIR`, `CODEX_HOME`,
`GROK_HOME` or (for OpenCode) the four `XDG_*_HOME` variables, and sign in through the same
official CLIs in Terminal. Pacemark never copies one account's credentials into another home.
Codex and the Grok Build CLI also offer device-code sign-in for each account; OpenCode signs in with the
Console device code. OpenCode reports only the active Console workspace, so track a second
workspace as a second account.

X Subscription’s separate-login setup uses the `grok` CLI and `GROK_HOME`. Pacemark can also show
a different login from `agent` or legacy `cursor-agent` on the same card. Copilot is single-account: its usage comes from the session logs of the CLI's default home, which a
separate Pacemark-owned home would never receive.
Antigravity is single-account because its CLI keeps sign-in in its own home and the Keychain;
isolating another account has not been proven.

**Settings → Accounts → ChatGPT** lists the default CLI login, T3 Code logins and added folders
together. The default is `~/.codex` or the absolute `CODEX_HOME` path in Pacemark’s environment.
Signed-in defaults track automatically and show as **CLI** by default. Settings identifies T3
logins by name, such as **100 (T3 Code)**. The popover and menu bar shorten distinctive names
to **100** and keep the source on names such as **Local (T3 Code)**. When a strong account ID
matches the default and one other login, one row shows both sources and opens their folder details.

T3 Code supplies folder paths and names. **Sign In** opens Terminal and runs the official
`codex login` for the selected `CODEX_HOME`. Attached homes use the CLI’s configured credential
store and Pacemark reads their usage through the official app-server. Pacemark rescans when
Terminal exits and prompts you after five minutes if sign-in is still open. **Stop Waiting**
ends the handoff in Pacemark. You can close Terminal yourself.

Codex uses the same account folder for usage, reset actions, Warm-up and Terminal sign-in.
The built-in account honors an absolute `CODEX_HOME` from Pacemark’s launch environment
and otherwise uses `~/.codex`. The CLI uses the credential store configured for the
selected home. Pacemark verifies tracked sign-ins through the app-server.

Stopping tracking leaves the folder in place. When two source paths resolve to the same
directory as the effective CLI home, Pacemark uses the CLI slot for that directory.

A newly found home without a verified sign-in stays in Settings with **Sign In** and **Add** until you sign in
or choose to track it. It doesn’t appear in the popover or count toward its sign-in notice.
Pacemark can keep reading a signed-in home even when its instance is off in T3 Code. An explicit
stop-tracking choice still applies after sign-in.
Rescans keep known homes and your tracking choices. If a folder disappears, Pacemark shows the
missing-folder status and keeps any readings that are still valid. T3 Code’s shared default
Claude login and managed Antigravity source also stay available when their instance is off.
When several configured Antigravity instances are available, Pacemark prefers an enabled one.
The Claude source in this menu represents the shared default CLI home. For another Claude
login, use **Add Source → Separate login**.

Add, rename or remove accounts in **Settings → Accounts**. Removing an additional account
deletes only its Pacemark-owned home; it does not touch the subscription, the built-in CLI login
or other accounts. Menu Bar settings let you choose which accounts and windows to display.

## Staying reliable

- Every CLI read has a hard deadline and a guaranteed kill of its whole process group, so a hung
  CLI can never stall the app.
- CLIs are found through your login shell's `PATH`, so a Finder-launched app still finds
  Homebrew, npm, nvm, asdf or mise installs.
- Reads are scheduled per account. Each CLI runs one read at a time, and timer reads back off
  when a CLI is busy, so polling never piles up. The default interval is 5 minutes, with a
  2-minute minimum.
- A failed read keeps the last known numbers, dimmed and labelled with their age, and retries
  on the next cycle. A number past its reset time is hidden rather than shown as current.
- Missing CLIs, signed-out accounts and other setup problems show a specific message and a
  next step. See [Troubleshooting](troubleshooting.md).
