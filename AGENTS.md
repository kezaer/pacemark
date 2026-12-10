# Develop Pacemark

Pacemark is a Swift 6 menu bar app for macOS 15 and later. Read [PRODUCT.md](PRODUCT.md) and [BEHAVIOR.md](BEHAVIOR.md) before any change. Update [BEHAVIOR.md](BEHAVIOR.md) with any behaviour change. Start UI work with [DESIGN.md](DESIGN.md) and [offline replay and live-window QA](docs/dev/LOCAL-MODELS.md). Apply changes across providers and accounts wherever the official client supports them. Document any exception.

## Build and test

Run these commands from the checkout with Xcode 27 selected. The tests use fixtures. Use demo accounts for UI verification.

```sh
swift build
Scripts/check-pacemark-copy.sh
Scripts/check-design-system.sh
Scripts/check-no-credential-reads.sh
Scripts/check-product-rules.sh
Scripts/check-product-lints.sh
Scripts/test-clean-test-preferences.sh
Scripts/check-test-preferences.sh swift test
Scripts/build-app.sh --deps-only
Scripts/test-mac-app.sh
```

**Run builds, tests and QA through Xiabo.** Every local build, test and QA run goes through
the Xiabo queue, so agents on one Mac never collide on the build slot, derived data or the
QA display. Run directly only a quick single-file compile check while editing, if at all.
Xiabo tests the *committed* revision, so commit (a work-in-progress commit is fine) and run
on that SHA. Use [`Scripts/ci.sh`](docs/ci.md), never bare `Scripts/ci-local.sh` (the engine
Xiabo runs) or a bare `swift test`:

```sh
Scripts/ci.sh run dev-swift-test                         # swift test (guarded)
Scripts/ci.sh run dev-mac-app-tests                      # hosted Mac app tests
Scripts/ci.sh run dev-ui-pass                            # UI pass, default mode (runs on `local`)
Scripts/ci.sh run dev-ledger-rhythm                      # Ledger geometry (runs on `local`)
Scripts/ci.sh run --qa -- Scripts/dev-run.sh ui-pass --pace-states   # a UI pass in another mode
Scripts/ci.sh run -- <any command>                       # ad hoc; add --qa for QA-display work
Scripts/ci.sh run dev-swift-test --rev <sha>             # a specific commit (default HEAD)
```

QA display work needs Accessibility and Screen Recording, and the hosted Mac app tests need a
console GUI session, so those runs are pinned to the `local` runner. Receipts, logs and QA output are under `xiabo receipt <id>`.

`.github/workflows/ci.yml` is the one definition of CI. Hosted and local runs are
interchangeable: iterate locally, and run on GitHub when there is no hurry. Before pushing,
and to test a PR as GitHub would (its merge result), run the jobs through Xiabo. The
engine, `Scripts/ci-local.sh`, executes the workflow’s shell steps, including the serial
timed suites and hosted layout tests with an explicit 1× backing scale. Run the rendered
1×/2× matrix on an unlocked graphical worker when hosted CI reports that it could not
complete capture.

```sh
Scripts/ci.sh local --pr N      # Xiabo runs the PR's merge result, then posts one commit status per job
Scripts/ci.sh local --rev SHA   # same for a pushed branch without a PR
Scripts/ci.sh local --pr N --job "Mac app tests"   # one job, for fast iteration
Scripts/ci.sh gh --pr N         # run the hosted workflow instead
Scripts/ci.sh status --pr N     # per job: which source reported last, and its state
```

**Merge rule.** A PR may merge when every CI job is green for its current head, from
either source (hosted check run or Xiabo commit status), and the result tested contains
the current base. `Scripts/ci.sh status --pr N` applies this rule. A push, or a new commit
on the base, makes older results stale.

Inject `DemoMemoryDefaults` into unit tests. For integration coverage that needs real preferences, declare a suite in `PersistentDefaultsFixture`. It uses the test run's preference ID, resets the domain before each test, and clears the domain and plist during teardown.

Run test and ad-hoc probe commands through `Scripts/check-test-preferences.sh`. The Mac app test wrapper and `Scripts/qa/ui-pass.sh` apply the guard automatically. Local runs check their own persistent fixture suites and new files outside those suites. Isolated CI checks the full inventory. Live QA allows first registration of the fixed ColorSync profile for each QA display it uses.

Use `Scripts/qa/rendered-matrix.sh`, `Scripts/qa/ui-pass.sh`, or
`Scripts/qa/ledger-rhythm.sh` for a batch of poses. For ad-hoc poses, wrap the
whole sequence in `Scripts/qa/pacemark-qa run -- <command>`. Keep all poses
inside that invocation. The controller gives each run its own display and
releases it with the fixture at the end. Use `Scripts/qa/display-smoke.sh
--display-only` to verify a single connection, reuse and teardown.

Verification has three tiers.

1. Run the build and fixture tests above, plus `Scripts/test-mac-app.sh` for changes to the hosted app.
2. Run the relevant [virtual-display pass](docs/dev/LOCAL-MODELS.md) for UI changes. Use `--real-shape` for account discovery and Codex reset-chip changes.
3. Run `Scripts/qa/live-smoke.sh` on the main display for menu-bar and popover changes and for every release SHA. Read its report. Use the targeted callout demo and real-shape passes for callout and account-discovery changes. See [the release guide](docs/RELEASING.md) for the publish gate.

Run `Scripts/qa/check-codex-contract.sh` when changing the Codex app-server request or response contract.

## Provider boundaries

Follow the [provider guide](docs/adding-a-provider.md) and the [provider read paths](docs/how-it-works.md). Keep provider transports injectable. Report failures as typed `FailureReason` values. Never log raw output, credentials or identities.
Pacemark never reads or reuses a sign-in credential written by a provider's client. Usage, identity and resets come from the official clients. API keys the user enters for spend reporting are stored in Pacemark's Keychain and sent only to that provider's official reporting API. Account identity may be read from non-secret client metadata (e.g. ~/.claude.json account fields).

- Claude usage comes exclusively from the official CLI's usage report. Never use the subscription OAuth endpoint, read its Keychain token, mint subscription tokens or impersonate the CLI. Use print mode only at the verified version floor (2.1.217) or later. A print miss or older version uses the PTY. Keep Remote Control disabled on interactive launches. Never run auth status during routine polling. Parse stable labels and keep valid partial windows. See the [Claude probe notes](docs/solutions/claude-print-mode-usage-probe.md).
- Run PTYs off the main actor. Resolve executables through the login shell, enforce deadlines, terminate the process group and wait for a quiet period across terminal repaints. ANSI stripping in regular expressions requires ICU escapes. Cache a failed Claude executable search within its refresh generation. User actions invalidate the search and an old completion cannot overwrite a newer generation.
- Built-in, Pacemark-owned and attached Codex homes use the official app-server for usage, account status and individually confirmed manual resets. Classify windows by their reported duration before falling back to slot order. Automatic expiring resets require explicit opt-in and use the official app-server for built-in, Pacemark-owned and attached homes. Never refresh credentials for an attached home yourself.
- Grok Build reads official billing through `grok` or `agent`. Keep ACP billing on `grok` and the official usage panel on legacy `cursor-agent`. Bracket structured usage with official status and preserve reported billing periods. Copilot reads usage records from local session logs and checks allowance with the CLI's local server. Keep prompts and tool output out of decoded data.
- Antigravity accepts only no-turn usage and credits answers. Suppress browser sign-in during probes. OpenCode uses its standalone usage operation and keeps all four XDG home overrides together for extra accounts. A confirmed workspace without Go completes setup.
- Keep routine polling free of model calls. [Warm-up](docs/dev/warm-up.md) spends quota and needs explicit consent. Keep it inert in demos and tests.

## Accounts and polling

Wire providers in AppComposition. PacemarkCore owns account storage, polling, parsers and scheduling. PollingEngine wakes for the earliest due account. AccountProbeScheduler serializes each CLI lane, taking the most overdue account first. UsageStore merges results on the main actor. Preserve per-window observation times across partial and failed reads.

Use the measured lane budget for retries and refreshes triggered by popover open, system wake or network return. These reads keep Copilot’s status cache and Antigravity’s sign-out and unsupported-client guards.

Use the engine account list for scheduling and setup. Use the display list for the popover, settings, menu bar and notification labels. Only strong identity matches may merge rows for display. Remembered accounts keep their last reading and never poll or fire reminders. On a login change, commit the slot record with its pending mirror before updating labels, reminders and continuity. Preserve crash recovery and park any new per-account state with its identity.

The default account uses the official CLI home. For added accounts preserve the provider's config-home environment on every read and handoff. Claude, Codex, Grok Build through `grok` and OpenCode support multiple accounts, tested to 20 per provider. Legacy `cursor-agent` and Antigravity lack verified isolated sign-ins. Copilot needs the default CLI's session logs. Remove only owned homes. Detach borrowed homes without deleting them. Hiding the default account leaves its login intact.

Use the account-scoped setup coordinator for Terminal handoffs. Keep Claude workspace trust separate from sign-in. Codex setup goes through its official CLI. Reject in-flight readings from a previous login generation. Provider capability failures belong to the capability coordinator, distinct from account verification. Only a confirmed absence ends final verification immediately. Keep demo setup, credentials, storage, launch-at-login and provider I/O isolated.

## Mac UI and compatibility

Use PacemarkSharedUI for stateless components. SwiftPM imports it as a module and Xcode compiles the files into the app target. Use the shared reset formatter and preserve unknown reset schedules. Use strict comparisons for Foundation dates to avoid unavailable back-deployed comparison symbols.

Use one rasterized status label. A timeline inside the native menu label can cause a status-item update loop. Keep drag positions in MeterRowsLayout. Avoid geometry and animation state on the whole popover. Verify window size, system glass and transitions in the real MenuBarExtra in light and dark modes. Keep the pinned popover for DialKit inspection.

Evaluate reminders only after a live merge with a live window and scheduled reset. Record delivery after the notification poster accepts the request. Deliver all alerts through Pacemark’s menu-bar callouts.

Evaluate the pace coach only from an accepted live merge, after display reconciliation, from what the history recorder kept, and never for a merged-away row or a window hidden from the display. Rolling windows have no tier. Keep its decision state in the `paceCoach.v1` ledger keyed by history owner and window. Proposals coalesce, are rechecked at flush (owner, cycle, eligibility, mute, switches, scope, preference revision), reserve cap capacity while submitted, and commit deliveries and caps only when the poster accepts, against the original owner. A first reading, a new cycle and a tolerance change baseline silently. The coach keys a cycle on the window's deadline and refill evidence, never on the history series (clearing history does not start a new quota cycle); the flush rechecks each moment against the current reading and clock. Replay changes with `--replay-pace` and inspect example copy in a bundled demo with `--demo-callouts`.
