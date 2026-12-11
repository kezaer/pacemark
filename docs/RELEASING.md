# Release Pacemark for macOS

`Scripts/release-cut.sh X.Y.Z` releases the green tip of `origin/main` and installs Pacemark into `/Applications`. Run it on the signing Mac, signed in to an unlocked console session. Use `--notes FILE` for custom Markdown, or omit it to use merged PR titles since the current appcast tag. The release body uses Markdown and the appcast embeds the notes as HTML with headings, paragraphs and bullets. `--no-install` leaves the installed app alone.

## One-time setup

- Select Xcode 27 and install XcodeGen, jq, gh and OpenSSL 3. Sign in with a GitHub account that can push release tags, create releases, dispatch Actions and push to `kezaer/homebrew-tap`.
- Install the Developer ID Application identity for team `46DQYGR8QP`, the `pacemark-notary` notarytool Keychain profile and the existing Sparkle signing key under account `pacemark`. The preflight signs a temporary executable, checks the notary profile and compares the Sparkle public key with the one used by the app.
- Install Enclosure Bar with Accessibility access. The smoke needs Enclosure Bar 1.3.7 or later (`wait_for_item`, `click_item` by bundle ID and session-ID cleanup): it clicks the demo's status item twice and requires the popover to open and close. The console user needs write access to `/Applications` for the temporary demo.
- In Settings → Pages choose **GitHub Actions**. Allow trusted default-branch dispatches to deploy to the `github-pages` environment without a manual approval. Protect the default branch and the release tags. Keep the tag's complete source and licensing material public.

## What the command does

1. It fetches main and checks the exact commit's required GitHub checks and commit statuses. It checks the tag, tools and signing access, reads the highest build across the live appcast and GitHub releases, including drafts and saves the next build number and notes locally.
2. It pushes a tag annotated with the build number on the tested commit. Xcode receives the release version and build as overrides.
3. Packaging and the main-display smoke start together. The smoke uses an isolated copy of the unsigned release product as soon as Xcode finishes. In parallel, the packager signs the app and DMG, submits both to Apple, staples them and signs the Sparkle update.
4. Once both stages pass, the publisher checks the signed app’s source revision and build against the tag, uploads the DMG, its SHA-256 and the appcast to a draft, then verifies the uploaded bytes and publishes. Packages are stored under `dist/<tag>/<commit>/`. The smoke report must match the version, build, commit and current macOS build and be at most 24 hours old.
5. The Mac downloads and verifies the public release assets, including signatures, notarization, bundle metadata and the feed's build number. The Linux workflow independently validates the appcast’s source revision, version and build against the tag, published DMG size and digest, Sparkle signature and feed order before deploying to Pages. The tap update runs locally in a dedicated checkout and rebases and retries if a concurrent push lands.
6. After the appcast serves the new assets and the cask is pushed, the installer quits the existing Pacemark, swaps in the verified app, checks its installed version and notarization, then launches it.

The command prints stage durations and the log path. Keep the invocation worktree when resuming. Its `.build/release-cut/<tag>/plan` pins the commit, build and notes, and `.build/release-cut/source` keeps a warm build checkout. Rerun the same command after a failure. A passing smoke is reused while fresh. Notarization submission IDs and results stay under `.xcode-derived/release/` in the build checkout. The highest live build must advance, so resume a pending release before cutting a later one. If main advances before either tag exists, the next run replans from green main. To recover a saved cut from before commit-scoped package verification, delete the unpublished local and remote tag, `.build/release-cut/<tag>` and the release checkout’s `dist/<tag>`, then retry from current main. If verification of a published release fails before Pages promotion, use `Scripts/release-cut.sh X.Y.Z --supersede` with a higher version to allocate a build above both GitHub and the feed.

A signed public DMG, Pages feed and Homebrew cask can advance independently when a downstream step fails. The command returns failure until the requested stages all complete.

Read-only network calls retry transport errors, HTTP 429 and HTTP 5xx with a short delay. Notarization waits have one five-minute deadline across attempts. Preflight takes the highest build from annotated tags, the live feed and uploaded release appcasts, including drafts. It checks at most four appcasts concurrently and reuses XML under `.build/release-cut/appcasts` only when its SHA-256 matches the current release inventory. An unreadable or malformed uploaded appcast stops preflight. After an ambiguous notarization submission failure, check Apple’s submission history before rerunning. The local resume record requires the submission ID.

## Rehearse without publishing

From a clean checkout, choose an unused numeric version and run:

```sh
Scripts/release-cut.sh 99.0.0 --candidate
```

The candidate uses the checkout's commit. It signs, notarizes, staples and verifies its DMG while running the smoke. It uses real Apple notarization and writes only local artifacts. It creates no tag, release, appcast deployment, cask update or installation. To rehearse packaging by itself, run `Scripts/release.sh package v99.0.0 --candidate`. Candidate artifacts are under `dist/candidates/<tag>/<commit>/`.

## Verification tiers

1. **Fixture tests.** Use [Xiabo](ci.md) for the build, fixture and hosted app checks in [AGENTS.md](../AGENTS.md).
2. **Virtual-display QA.** Run the relevant [UI pass](dev/LOCAL-MODELS.md) in both appearances. Use `--real-shape` for Codex popover and Accounts coverage. Use the callout demo when reviewing callout presentation.
3. **Live smoke.** Run `Scripts/qa/live-smoke.sh` from a clean checkout for menu-bar and popover changes. It verifies that the demo launches, Enclosure Bar locates the live status item, and, when supported, two clicks open and close the native popover. It writes `.build/live-smoke/<sha>/report.json` and removes the temporary demo. The release cutoff uses the same checks against its versioned build.

The smoke leaves the app's account, reset and callout examples to fixture tests and the targeted UI passes. It does not run the alert playback, open Settings or grade screenshots.
