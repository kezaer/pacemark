# Release Pacemark for macOS

Finder, Sparkle and Homebrew use the same stapled Apple-silicon DMG. A successful Gatekeeper assessment permits installation without a security override. macOS can still ask for ordinary first-open confirmation.

## Configure distribution once

1. Rename the public fork to `kezaer/pacemark`. Keep the GPL license, the NOTICE and the complete source available. Main starts from one squashed commit; the earlier history is in the upstream project. Enable Actions. In Settings → Pages choose **GitHub Actions**. Reserve the Pages site for the appcast.
2. Protect the default branch and release tags. Restrict the `release` and `github-pages` environments to approved release refs. Allow trusted default-branch dispatches for promotion. Configure required reviewers. Supply an ephemeral Apple-silicon runner with Xcode 27, Homebrew and jq through the repository variable `RELEASE_MACOS_RUNNER`. The default label is `xcode-27`. Promotion and the tap job only verify signed artifacts, so they run on GitHub's standard `macos-latest` runner.
3. For local packaging, install the Developer ID Application identity for team `46DQYGR8QP`. Confirm its private key is available with `security find-identity -v -p codesigning`. Validate the saved notary profile with `xcrun notarytool history --keychain-profile pacemark-notary`. Check the Sparkle public key with `generate_keys --account pacemark -p` in the pinned tool directory under `.xcode-derived/SourcePackages/artifacts/sparkle/Sparkle/bin`. It must match the public key in project.yml. Preserve the existing signing key.
4. For hosted packaging, provision the protected release environment from the operator's secure backups. Set secrets `DEVELOPER_ID_P12_B64`, `DEVELOPER_ID_P12_PASSWORD`, `ASC_P8_B64` and `SPARKLE_PRIVATE_KEY`. Set environment variables `ASC_KEY_ID` and `ASC_ISSUER_ID`. The package job imports the identity into a temporary keychain on that runner.
5. Initialize the public `kezaer/homebrew-tap` repository with a default branch. Add a write-enabled deploy key to that repository and store its private key as the `homebrew-tap` environment secret `TAP_DEPLOY_KEY`. The tap job pushes the cask with it. Users trust the tap once with `brew trust kezaer/tap`, then install with `brew install --cask kezaer/tap/pacemark`. If the tap job fails, update the cask locally with `Scripts/bump-homebrew-tap.sh <tag> "$(brew --repository kezaer/tap)"` from a checkout at the tag.

## Cut a release with one command

`Scripts/release-cut.sh X.Y.Z --notes notes.md` runs the whole local-signing path below, starting from a clean checkout of main:
1. It opens the version bump PR (the next build number, `xcodegen`, the notes) and sets it to auto-merge. Main requires the three CI checks, so the PR merges only once they pass. `--ci local` runs them through Xiabo; the default is GitHub.
2. It runs the live smoke on the merge commit, then tags it.
3. It signs, notarizes and publishes on this Mac.
4. It dispatches promotion. If no macOS runner takes promotion within 15 minutes, it verifies locally, promotes on Linux and bumps the tap here.
5. It waits until the feed offers the new build, then installs the notarized DMG into `/Applications`. `--no-install` skips this.

Each stage checks whether it already happened, so rerun the same command after a failure.

## Cut a release

1. Confirm the highest previously distributed Pacemark build. Start at build 2 only if build 1 is the highest. Increment the build for every update. Check that the intended tag is unused, including inherited tags.
2. Merge the version bump, release notes and build inputs into the default branch. Put the notes in `docs/release-notes/<tag>.md` so the publisher includes them on the release page. Require green Mac CI. The release page links to the corresponding source. Keep the source and build scripts at that exact tag. Sparkle's source and distribution licenses are available at its [2.9.4 release](https://github.com/sparkle-project/Sparkle/releases/tag/2.9.4).
3. Run the three verification tiers below at the clean release commit. Tag that commit with `git tag -a v1.0.0 -m 'Pacemark 1.0.0'` and push the tag to the fork.
4. Choose local or hosted packaging. For a local release, use a clean checkout at the tag with XcodeGen, jq, gh and OpenSSL 3 or newer. Export `OPENSSL="$(brew --prefix openssl@3)/bin/openssl"` if the system binary is LibreSSL. Run `Scripts/release.sh package v1.0.0`, then `Scripts/release.sh publish v1.0.0` from the same checkout. Keep the three files under `dist/v1.0.0/` together. Dispatch promotion with `gh workflow run release.yml -f promote_tag=v1.0.0`. For Actions packaging and publication, submit the verified report as described below.
5. On interruption, rerun the failed job or the same local command. The package work directory under `.xcode-derived/release/<tag>/<commit>/` retains notarization IDs and results. Keep the original signed artifacts when resuming a partial draft upload. A published release is immutable. To retry promotion or the tap, dispatch the published tag again. If no macOS runner picks up promotion, run `Scripts/release.sh promote <tag>` on a Mac, then dispatch with `-f promote_tag=<tag> -f verified_locally=true`. That promotes on Linux and skips the tap job, so update the cask locally as described in setup step 5. To roll back app behavior, publish a corrected release with a higher build.
6. Download the published DMG on a clean Apple-silicon Mac. Open it with quarantine intact, drag Pacemark to Applications and launch. Repeat offline with a fresh download. Check provider sign-in and reads with hardened runtime. Rehearse both manual updating and automatic installation on quit between two signed builds on a separate test feed. Before raising the minimum macOS version, extend the appcast generator to retain the last compatible build.

To verify a clean local commit before tagging, run `Scripts/release.sh package v1.0.0 --candidate`. It signs, notarizes, staples and assesses the app and DMG and verifies the Sparkle feed. Find the artifacts under `dist/candidates/v1.0.0/<commit>/`. Package the published tag separately after the release merge.

For a pre-integration rehearsal, run `Scripts/release.sh package v0.0.0-test --local-test`. For a signing-only rehearsal use `Scripts/release.sh package v1.0.0-rc1 --local-test`. It returns after verifying the signed app. The staged copy omits the old widget and signs the host without app-group or iCloud entitlements. The v0.0.0-test rehearsal submits the app and disk image to Apple. Both publishing subcommands require a numeric production tag.


## Verification tiers

1. **Fixture tests.** Run the build, copy, design and Swift tests in [AGENTS.md](../AGENTS.md). Run `Scripts/build-app.sh --deps-only` and `Scripts/test-mac-app.sh` for the hosted suite. Run `Scripts/qa/check-codex-contract.sh` when changing the Codex app-server contract. It generates schema with a fresh empty CODEX_HOME and compares it to requests emitted to a local fixture peer and outcomes decoded by Pacemark.
2. **Virtual-display QA.** Run the relevant [UI pass](dev/LOCAL-MODELS.md) in both appearances. The native status item and active Space belong to tier 3. Use the `--real-shape` pass for the Codex popover and Accounts settings.
3. **Live smoke.** Required for every release commit and changes to menu-bar, callout, status-item or account-discovery behavior. From a clean checkout, run `Scripts/qa/live-smoke.sh` in an unlocked macOS console session with Screen Recording access for the invoking host, ImageMagick and a writable `/Applications`. Keep the main screen awake and leave focus and the pointer alone during the run. Settings briefly takes focus as part of the check. At the end the smoke clicks the demo's own status item to open and close its popover. It is the only click the smoke makes, and it returns the pointer afterwards. The step needs Enclosure Bar (`brew install --cask kezaer/tap/enclosure-bar`) with Accessibility access, and Accessibility for the app that runs the smoke so it can post the clicks. Enclosure Bar keeps the item visible for a few seconds, revealing it from the overflow if needed, and moves nothing else; the report records that the menu bar was restored. The step checks that the popover lists every fixture account and closes on the second click, and keeps `popover.png`. If another Enclosure Bar session is active, the step is skipped and left alone. `--skip-menu-bar` skips it on purpose; either way the report records why. The script stages and removes its dedicated demo bundle. It writes `.build/live-smoke/<sha>/report.json` and keeps the matching strip captures and filtered logs in the adjacent run directory. The screen captures can include the desktop beneath the strip. Review them before sharing.

For hosted packaging, pass the local report from the release commit to the protected default-branch workflow. Tag pushes alone do not publish.

```sh
tag=v1.0.0
sha=$(git rev-parse "refs/tags/$tag^{commit}")
jq -c --arg tag "$tag" '{release_tag: $tag, live_smoke_report: tojson}' \
  ".build/live-smoke/$sha/report.json" | gh workflow run release.yml --ref main --json
```

The publisher requires a report from the last 24 hours with the release SHA, app build and approved macOS build. Local publishing compares against the current Mac. For hosted publishing set the repository variable `LIVE_SMOKE_MACOS_BUILD` to the approved smoke Mac's `sw_vers -buildVersion` value. The hosted workflow validates with its own copy of the gate before packaging and again before publishing. For an emergency override, set `PACEMARK_LIVE_SMOKE_OVERRIDE_REASON` locally or supply `live_smoke_override_reason` with `release_tag` in the hosted dispatch. Give a one-line reason. The publisher logs the reason with the tag, SHA and UTC timestamp. The local copy is under `.xcode-derived/release/<tag>/<sha>/live-smoke-override.log`. Actions records the reason in both job logs and summaries.
