# Brand Icon Sources

These source SVGs are bundled for provider identity in Pacemark's UI.

- `claude-color.svg`: LobeHub static SVG icon package, `claude-color` icon. LobeHub lists the official site as `https://claude.ai`.
- `codex-light.svg` and `codex-dark.svg`: OpenAI blossom from the [OpenAI Agents SDK](https://github.com/openai/openai-agents-python/blob/main/docs/assets/logo.svg), trimmed and filled with light-appearance or dark-appearance ink.
- `x-logo.svg`: [X Brand Toolkit](https://about.x.com/en/who-we-are/brand-toolkit), `logo.svg` from the X logo download. Path unchanged, viewBox trimmed and fill set to black for template tinting.
- `grok-light.svg` / `grok-dark.svg`: LobeHub static SVG icon package, monochrome `grok` icon (`fill="currentColor"`), rendered here with an explicit near-black fill for light surfaces and near-white for dark. LobeHub lists the official site as `https://x.ai`.
- `copilot-light.svg` / `copilot-dark.svg`: GitHub Primer Octicons 19.15.1 (MIT license, `https://github.com/primer/octicons`), `copilot-24` icon, paths unchanged, rendered with the same explicit light and dark fills as Grok and Cursor and trimmed to a `0 1.985 24 20.03` viewBox. The official site is `https://github.com/features/copilot`.
- `opencode-light.svg` / `opencode-dark.svg`: OpenCode's official brand files, `https://opencode.ai/brand/files/opencode-logo-transparent-light.svg` and `…-transparent-dark.svg` (linked from `https://opencode.ai/brand`; the same files are `services/site/public/brand/files/` in `https://github.com/anomalyco/opencode` at commit `85a043926abf98ca967a24b7c12c0aa6b7d81cd3`), retrieved 2026-11-12. Paths unchanged and already trimmed (the 240 × 300 artboard is all ink), rendered with the same explicit light and dark fills as Grok, Cursor and Copilot in place of OpenCode's `#1F1F1F` / `#EEEEEE`, and given a 19.2 × 24 intrinsic size. The inner block keeps OpenCode's own translucency (0.2 light, 0.28 dark), written as `opacity` rather than `fill-opacity` because AppKit's SVG renderer ignores `fill-opacity` and drew the block solid; for one unstroked path the two are the same.
- `gemini-color.svg`: LobeHub static SVG icon package `@lobehub/icons-static-svg` 1.102.0 (MIT license, `https://github.com/lobehub/lobe-icons`), `gemini-color` icon (`https://cdn.jsdelivr.net/npm/@lobehub/icons-static-svg@1.102.0/icons/gemini-color.svg`, the Gemini four-point sparkle with Google's blue, green, red and yellow gradient), retrieved 2026-12-09. It is the mark for the Google AI Ultra card (Antigravity usage) and replaces the Antigravity logo. The outline is unchanged. Two edits keep it faithful in AppKit: CoreSVG ignores arc commands whose flags run into the next number (`01-4.45`), so the same path is rewritten with spaced flags, and the `1em` size and 24-unit artboard become the 22-unit ink box (`viewBox="1 1 22 22"`). The three gradients are plain linear gradients, so AppKit draws them as the original does. The menu bar draws the sparkle's alpha as a silhouette in the gauge colour, like the other marks, so no separate monochrome file ships. The outline is the same one LobeHub's monochrome `gemini` icon and simple-icons' `googlegemini` use.

OA2 (Sep 2026): every file's `viewBox` (and `width`/`height`) is trimmed so the path's tight
ink bounding box *is* the viewBox — no art was scaled or re-pathed, only the frame around it.
That makes "how big is this mark" a property of the artwork, which is what `PacemarkBrandMark`'s
one sizing rule (larger ink dimension = 13/15 of the slot, centred in it) stands on. Grok,
Cursor, Copilot and OpenCode trim to non-square boxes and are deliberately *not* padded back to square. `BrandMarkInkTests`
re-measures the shipped SVGs, so re-importing an untrimmed icon from LobeHub fails the suite.

The Grok, Cursor, Copilot and OpenCode marks are monochrome brands, so each ships as a light/dark pair (the macOS popover selects by `ColorScheme`). Claude and Gemini ship a single color mark that reads on both schemes.

OpenAI's and Google's brand guidelines say to use their marks only when directly related to their services, to follow their style guides and usage terms, and not to imply endorsement. Pacemark uses each provider mark only to identify the user's own usage source for that provider, never to imply endorsement.
