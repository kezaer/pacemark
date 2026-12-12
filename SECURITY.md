# Report a security issue

Use [private vulnerability reporting](https://github.com/kezaer/pacemark/security/advisories/new) for issues involving sign-in, credential storage or account isolation. Include the Pacemark and macOS versions, the provider and steps to reproduce with a test account. Remove tokens, email addresses and raw provider logs before sharing evidence.

Pacemark reads usage, identity and resets from official clients. If stable Grok explicitly rejects headless usage after ACP billing is unavailable, Pacemark uses the selected Grok home's sign-in token and user ID only for a read-only request to xAI's legacy CLI billing endpoint. API keys the user enters for spend reporting are stored in Pacemark's Keychain and sent only to that provider's official reporting API. Account identity may be read from non-secret client metadata (e.g. ~/.claude.json account fields).
