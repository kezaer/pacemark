# Run CI on GitHub or locally

CI is one set of jobs, defined once in `.github/workflows/ci.yml`. A PR gets the same three
results whichever machine ran them. When iterating, run locally. When there is no hurry,
run on GitHub.

| Job key | Hosted name (the status context) |
| --- | --- |
| `swift-package` | `swift build + swift test` |
| `mac-app-tests` | `Mac app tests` |
| `qa-display-smoke` | `QA display and rendered layout` |

## Commands

```sh
Scripts/ci.sh local --pr 164                  # all jobs on the PR's merge result, through Xiabo
Scripts/ci.sh local --pr 164 --job "Mac app tests"
Scripts/ci.sh local --rev <sha>               # a pushed branch without a PR; statuses go on that SHA
Scripts/ci.sh local --pr 164 --dry-run        # show the Xiabo submissions and status posts
Scripts/ci.sh local --prs 164 165 166         # several PRs merged together, tested once
Scripts/ci.sh gh --pr 164                     # rerun (or start) the hosted workflow
Scripts/ci.sh status --pr 164                 # which source reported each job last
```

`local` tests what GitHub would test: `refs/pull/N/merge`, the PR merged into its current
base. It stops if the PR is not mergeable or GitHub's merge ref lags the head or base. It
submits one Xiabo recipe per job, so the three jobs spread across Mac runners, waits for
the receipts, and posts a commit status on the **PR head SHA** per job. The context is the
hosted job name, so required checks and the PR checks list see one name per job whichever
source reported. The description names the runner, the Xiabo job and the merge and base
SHAs.

A `--pr` run of every job replaces that PR's hosted CI, once every local job has passed.
Until then the hosted run keeps going as a fallback, so a local failure or a Xiabo timeout
leaves nothing cancelled. Then, right before the final statuses:

- It cancels the PR's own queued or running hosted runs: `pull_request` runs that GitHub ties
  to this PR number. It leaves alone, and reports, push and `workflow_dispatch` runs, runs tied
  to another PR or to none (fork PRs), reruns (attempt 2 and later), and runs where a job has
  already passed or failed. Cancelling those would leave a check that blocks the merge and
  could not be deleted, so they finish on their own.
- It deletes the runs it just cancelled, once each has settled. GitHub's required checks count
  a cancelled check run as failing even beside a passing status of the same name, so
  auto-merge would never fire. A run is deleted only if it is the first attempt, concluded
  `cancelled`, and no job in it passed or failed (a passed `Changed paths` helper is the one
  exception). The same rule covers the PR's runs that an earlier run cancelled but never
  cleaned up (a timeout or a slow cancel), so a retry clears them. `ci.sh` knows which runs it
  cancelled from a record it writes as soon as GitHub accepts each cancel
  (`$(git rev-parse --git-common-dir)/pacemark-ci/cancelled.json`); a run someone cancelled by
  hand is never in it and is left alone. An entry goes once its run is deleted, already gone, or
  settled without a cancelled check; while its cancelled check still blocks, the entry stays, so
  every retry reports it again. The record is updated under a file lock. A run where a job finished
  while the cancel landed (a real result beside a cancelled check) is kept, with a warning that
  gives the recovery command, `gh run rerun <id> --failed`.
- It posts the final statuses after the deletions, because auto-merge re-checks on a status
  event, not on a deletion.

A run of a strict subset of the jobs (`--job`) and any `--rev` run never cancel or delete
hosted runs. It exits non-zero if any job did not pass and prints the log tail of
each failure.

### Several PRs in one run

When several PRs wait for CI, `local --prs A B C` tests them together instead of queueing a
run per PR. A batch means "these pass together; merge the whole batch".

It fetches every head and merges them in order onto their shared base. It then squashes the
result into one commit whose only parent is the base tip, kept at `refs/pacemark-ci/batch-A-B-C`.
The commit carries a `Pacemark-CI-Base: <base>` trailer. `Scripts/ci-ui-changed.sh` diffs
against that base, both when `ci.sh` decides whether to submit screen QA (`--base`) and in the
Xiabo replay, so a batch on any base branch gates screen QA on exactly the batch's own paths.
Each selected job runs once on that commit.

- **All jobs pass:** every status description is built first and checked against GitHub's
  140 characters; a long PR list collapses to `#101…#117 (17 PRs)`. Then it checks that the base
  tip and every PR head are still what was tested, that every PR is still open, and that none
  has auto-merge on (auto-merge would land that PR alone as soon as its statuses arrive). If any
  check fails it posts nothing and exits 1; for auto-merge, disable it
  (`gh pr merge N --disable-auto`) or run each PR with `--pr N`. On a full run it then replaces
  each PR's own hosted runs by the `--pr` rule, checks everything again (the cleanup waits for
  runs to settle), and only then posts the same statuses as a `--pr` run on every head, ending
  `batch #A #B #C · merge together`. If a cancelled hosted check still blocks a PR after the
  cleanup (a run kept above, e.g. one where a job finished mid-cancel), it says so and exits 1
  instead of reporting PASSED. The same goes when its earlier recorded cancels could not be
  looked up ("unable to verify earlier cancelled runs for #N"); the cancels just made are still
  cleaned up.
- **Merging is yours:** a pass means the PRs work together, not one by one. Merge the whole
  batch, in the order the command prints. Leaving one out means testing the rest again.
- **A job fails:** nothing is posted on the PR heads, because the run cannot tell which PR broke
  it. Hosted runs are left going. The command prints how to split the batch (two halves, or
  `--pr N` per PR).
- **Two PRs conflict:** it stops before running anything and names the pair (or the PR that no
  longer merges into the base). Leave that PR out and run it alone.

Rerunning the same command while jobs are queued or running attaches to them (Xiabo reuses
an identical queued request). Use `Scripts/ci.sh`, not bare `Scripts/ci-local.sh`: local
runs go through Xiabo so they share the build queue and leave a receipt.

## Merge rule

A PR may merge when every CI job is green for its current head, from either source, and the
result tested contains the current base. `Scripts/ci.sh status --pr N` prints each job's
newest report and applies the rule. For a Xiabo status it compares the recorded base SHA with
the branch tip. For a hosted run it checks that the run started after the base tip landed.
A job whose newest report is a failure or pending is not green, even if an older report
passed.

## Other local runs

Local builds, tests and QA also go through Xiabo, so agents on one Mac do not collide.
Xiabo builds the committed revision, so commit first.

```sh
Scripts/ci.sh run dev-swift-test        # also dev-mac-app-tests, dev-ui-pass, dev-ledger-rhythm
Scripts/ci.sh run --qa -- Scripts/dev-run.sh ui-pass --pace-states
Scripts/ci.sh run -- Scripts/check-product-lints.sh
```

A recipe's command is fixed, so a mode or argument needs the ad hoc `--` form. `--qa` pins
the run to `local`. Underneath, `ci.sh` calls
`xiabo submit --repo . --rev SHA --app Pacemark --platform macos --requires os=macos
--requires xcode=27 [--worker local] [--recipe NAME | -- COMMAND]`. QA output of `dev-run.sh`
is kept with the receipt (`xiabo receipt ID`).

## Recipes and runners

`.xiabo/recipes.json` has one recipe per CI job, plus `dev-*` recipes for the other runs. Each runs `Scripts/ci-local.sh <job>` and requires
macOS with the Xcode 27 SDK. Xiabo reads the recipe from the revision it tests, so the merge
result must contain the file. A test (`Scripts/test-ci-tool.sh`) fails if a recipe and a job
in `ci.yml` drift apart.

`qa-display-smoke` needs a virtual display plus Accessibility and Screen Recording, and
`mac-app-tests` reads window-server geometry (on `air32`, which has no console GUI session,
`MenuBarOverflowTests.calloutFrames…` saw no frames and failed). Only the `local` runner is
known to have what both need, so their recipes carry `"ci": {"pin": "local"}`, which
`ci.sh` turns into `--worker local`. `swift-package` runs on any Mac runner. To widen the
pinned jobs: give another Mac a logged-in console session plus those permissions, tag it
(`xiabo workers tag ID gui`), then replace the pin with `"tag=gui"` in that recipe's
`requires`. `ci.sh local --worker ID` overrides the pin for one run.

Xiabo stops a job after 15 minutes without output or 60 minutes in total.

## Live QA that could not run fails the job

The live-window steps of `qa-display-smoke` (display connection, Ledger geometry, hover tips and
the 1×/2× rendered matrix) need an unlocked graphical session, a virtual display, Accessibility
and Screen Recording. A runner without them used to report "infrastructure unavailable" and
pass, so a green job could mean nothing was checked. Each of those steps now runs through
`Scripts/qa/require-live.sh`. When the step exits 77 (unavailable):

- **In CI** (`CI=true`, which GitHub and `Scripts/ci-local.sh` set) the job fails. The last line
  of the step log is `live QA could not run: <step>: <reason>`, where the reason is the
  tool's own message, for example `Accessibility permission required for python3.14
  (~/Library/Application Support/Xiabo/Runner/python/bin/python3.14)`.
- **Outside CI** (an ad-hoc run by a developer) the step is skipped with a `SKIPPED (not CI)`
  notice and exits 0, as before.

`Scripts/ci.sh local` posts a failure status whose description says so, for example
`Xiabo #32 on local · failed: live QA could not run: Accessibility permission required…`, and
prints `live QA could not run: …  (not a code failure …)` above the log tail. It is a
runner problem, not a code problem.

**To fix it:** on the runner Mac, unlock the console session, then in System Settings → Privacy &
Security grant **Accessibility** and **Screen Recording** to the process path in the message
(for Xiabo that is `~/Library/Application Support/Xiabo/Runner/python/bin/python3.14`; add it
with the + button, or add the app that launches the runner). Restart the runner if the
permission was added while it ran, then rerun `Scripts/ci.sh local --pr N`.
`Scripts/qa/test-require-live.sh` covers this behaviour and also fails if a workflow step
handles exit 77 on its own again.

## What runs on a pull request

- **Screen QA only for UI changes.** `Scripts/ci-ui-changed.sh` decides. The `QA display and rendered layout` job is skipped when every changed file is on its non-UI list (docs, CI and release tooling, data providers, agent access, core tests). Anything else runs it, and pushes to main always do. GitHub's `changes` job, `ci-local.sh` and `ci.sh local` all ask the same script; `ci.sh` posts `skipped: no UI paths changed` as a green status. Force the job locally with `PACEMARK_CI_FORCE_UI=1`.
- **2x on PRs, 1x nightly.** PRs render the smoke fixtures at 2x. The nightly `Full rendered layout` workflow renders every fixture at 1x and 2x and reruns the app layout suites at a 1x backing scale.
