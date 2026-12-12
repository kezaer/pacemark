# Pacemark

Pacemark shows AI subscription usage in the Mac menu bar. Track Claude, ChatGPT (Codex CLI), X Subscription, Google AI (Antigravity CLI), GitHub Copilot and OpenCode Go. X Subscription reads the Grok Build CLI (`grok`) or Agent CLI (`agent`) and shows a shared allowance once. Open the popover to see each account's remaining allowance, when it resets and how your spending pace compares with the time left.

<img src="docs/images/popover-light.png" alt="Usage meters and reset times in the light popover" width="384">
<img src="docs/images/settings-dark.png" alt="Menu Bar settings in dark mode" width="480">

## Install

Use an Apple silicon Mac running macOS 15 or later. Download the DMG from [Pacemark releases](https://github.com/kezaer/pacemark/releases), open it and drag Pacemark into Applications. Or install with Homebrew:

```sh
brew trust kezaer/tap
brew install --cask kezaer/tap/pacemark
```

Sign in to the official CLI for each subscription you want to track, then choose your providers in **Settings › Accounts**.

If you installed Pacemark with Homebrew, you can also update it with `brew upgrade --cask pacemark`.

## Agents

Agent access is off by default. In **Settings › Agents**, turn on **Allow agents to read pace**. Copy the address shown there (usually `http://127.0.0.1:47231/mcp`) to connect an MCP client. Agents on this Mac can read the pace data Pacemark already has. Agent requests are read-only and start no new readings.

With Pacemark running, use `pacemark pace --json` or add `--provider codex` to filter by provider. Homebrew puts `pacemark` on your PATH. For DMG installs, use **Install** in the **Command line** section of Agents settings.

Use `pacemark update --check` or the MCP `update` tool to check for a release. Run `pacemark update` to open Pacemark’s update window and confirm the install there.

## Privacy

Pacemark reads Claude usage from the official CLI's output. It never uses Claude subscription OAuth tokens or calls private Claude endpoints. Codex and X Subscription can read usage with their CLI's saved sign-in. Routine checks send no model prompts. Optional warm-up sends a short message and consumes quota. See [provider read paths](docs/how-it-works.md) and the [privacy policy](PRIVACY.md).

## Build from source

With Xcode 27 installed, run `swift build` and `swift test` in the checkout. To create Pacemark.app, follow the [development guide](docs/development.md). Maintainers can follow the [release guide](docs/RELEASING.md) to package the DMG.

## Credits and license

Pacemark by Nikolai Fateev is a GPL-3.0 modified version of Headroom by Kyle Zantos. See the [license](LICENSE) and [notices](NOTICE).
