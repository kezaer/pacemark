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
| Usage history | Each limit's displayed percentage over time, kept on this Mac for the current and previous reset cycle in `~/Library/Application Support/Pacemark/usage-history.v1.bin`. It is recorded only from live readings that name the login a row is bound to (or, for OpenCode and Antigravity, under the row itself), follows a login across default-login changes and is erased with the account. Settings › General › Pace tolerance › Forget history erases it at once; the row reports success only after the erase reaches the disk. The pace coach and the recent-rate hint read it. |
| Warm-up | An opt-in message that spends subscription quota to start an eligible idle window. See [warm-up rules](docs/dev/warm-up.md). |
| Pace notifications | Banners from the pace coach, set in Settings › Notifications › Pace. **Using very fast** (red fast, confirmed by two readings, at least a tenth into the window), **out of quota early** (the limit reports 0% left, or the provider says it is reached, with more than a tenth of the window to go) and **back on pace** (a red stint that returns to green). Each fires at most once per stint or cycle, at most 3 warnings and 2 notes of praise a day, and never for a state that already existed when the coach started or when you moved the pace limits. Warnings play a sound; praise is silent. A banner's options mute that limit until it next refills (a correction or a skipped week keeps the mute), or open Settings. Rolling windows get none. |
| Recent rate | The hover tip on a reading: how much was used over the last hour (5-hour windows), 24 hours (weekly) or 7 days (monthly), when the history shows enough movement and polls; otherwise the average since the last reset. |
