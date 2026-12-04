# Report a security issue

Use [private vulnerability reporting](https://github.com/kezaer/pacemark/security/advisories/new) for issues involving sign-in, credential storage or account isolation. Include the Pacemark and macOS versions, the provider and steps to reproduce with a test account. Remove tokens, email addresses and raw provider logs before sharing evidence.

Pacemark uses official provider clients for usage, identity and resets. Pacemark never reads, stores or sends provider credentials. Credential file access is limited to existence and filesystem metadata checks.
