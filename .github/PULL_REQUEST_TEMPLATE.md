## Accepted issue

<!-- Outside code PRs: link the GitHub issue that the maintainer labeled `accepted`.
Wait for acceptance before implementation. Tiny docs fixes and maintainer changes are exempt;
write "Tiny docs fix" or "Maintainer change" here instead. -->

## What happened

<!-- The problem or the missing behavior, in plain words. Link the issue if there is one. -->

## Fix

<!-- What changed and why this way. Say which providers it covers; if it can't cover every
supported provider, say why. Stay within the accepted issue's scope.
New providers: describe the read path and evidence using docs/adding-a-provider.md. -->

## Tests

<!-- What you ran: `swift build`, `swift test`, the app tests, a demo scenario.
For UI changes, add before and after screenshots in light and dark. -->

- [ ] I've read [CONTRIBUTING.md](../CONTRIBUTING.md).
- [ ] This follows every rule in [PRODUCT.md](../PRODUCT.md). If it changes a rule or a default, the owner decided it and the rule, its tests and `Tests/Fixtures/product-defaults.json` change here.
- [ ] Behaviour changes are reflected in BEHAVIOR.md.
- [ ] This doesn't read or reuse any provider's sign-in tokens (see "The one rule" in CONTRIBUTING.md).
