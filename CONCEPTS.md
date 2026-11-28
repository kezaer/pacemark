# Pacemark vocabulary

| Term | Meaning |
| --- | --- |
| Account | A tracked provider login. One provider can have several accounts where its client supports isolated homes. |
| Window | A provider's allowance over a period, such as five hours or a week. Each window has its own usage and reset information. |
| Meter | The usage display for a selected account and window in the menu bar. |
| Runs out first | Automatic window selection for a meter. Pacemark chooses the most constrained eligible window. |
| Count | The display choice between **What's used** and **What's left**. Both use the same provider reading. |
| Pace | Remaining quota compared with what would be left at an even rate. By default, a difference of up to 10 percentage points is green, more than 10 and up to 20 is yellow, and more than 20 is red. Settings › General lets you change the limits. The same bands apply when you use quota faster or slower than an even rate. |
| Summary tiles | The summaries selected for the top of the popover. |
| Usage history | Each limit's displayed percentage over time, kept on this Mac for the current and previous reset cycle in `~/Library/Application Support/Pacemark/usage-history.v1.bin`. It is recorded only from live readings that name the login a row is bound to (or, for OpenCode and Antigravity, under the row itself), follows a login across default-login changes and is erased with the account. Settings › General › Pace tolerance › Forget history erases it at once; the row reports success only after the erase reaches the disk. The future pace coach and burn hints read it. |
| Warm-up | An opt-in message that spends subscription quota to start an eligible idle window. See [warm-up rules](docs/dev/warm-up.md). |
