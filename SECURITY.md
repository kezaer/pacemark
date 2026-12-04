# Report a security issue

Use [private vulnerability reporting](https://github.com/kezaer/pacemark/security/advisories/new) for issues involving sign-in, credential storage or account isolation. Include the Pacemark and macOS versions, the provider and steps to reproduce with a test account. Remove tokens, email addresses and raw provider logs before sharing evidence.

Pacemark never reads or reuses a sign-in credential written by a provider's client. Usage, identity and resets come from the official clients. API keys the user enters for spend reporting are stored in Pacemark's Keychain and sent only to that provider's official reporting API. Account identity may be read from non-secret client metadata (e.g. ~/.claude.json account fields).
