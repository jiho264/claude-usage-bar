# claude-usage-bar

macOS menu bar app (single Swift file, `Sources/main.swift`) that polls Claude Code usage every 5 s and shows the 5-hour and 7-day usage with time to reset.

- **Public** git repo (jiho264/claude-usage-bar): no private data; commits use the GitHub noreply identity set in the repo's local git config. Push after every commit.
- Display: two columns separated by a plain gap (no separator). Big line `5h:NN%  7d:NN%`, small line the time left (`1h 15m`, `4d 11h`), right-aligned within each column. Color by usage: <80 green, <90 yellow, else red. Text sizes follow ChargerWatt: percentage = its watt text size, time = its `BATTERY` label size.
- Menu (click): one independent bar per window (5h, 7d). The bar fills left to right with the usage (same green/yellow/red thresholds); one vertical marker moves right as the window's time passes (5 h or 7 d total). Marker is green while it is behind the usage fill, red once it is ahead. `BarsView` in `main.swift`; scripted clicks need accessibility permission (not granted), so check the menu by rendering the view to a PNG.
- Live copy: `~/Applications/ClaudeUsageBar.app`, started by LaunchAgent `io.github.claude-usage-bar` (`~/Library/LaunchAgents`).
- Change + test: edit `Sources/main.swift`, run `./install.sh` (rebuilds and restarts), check `ClaudeUsageBar --once` prints a usage and look at the menu bar. Flow: branch, PR, squash merge, delete merged branches so only `main` is left.
- Token comes from Keychain item `Claude Code-credentials`; never log or write it. The only network call is the usage API fallback.
- Data: primary source is `~/.cache/claude-usage-bar/rate_limits.json`, written by the status line script (`~/.claude/statusline-command.sh`, from `custom-claude-status-bar-setup`); fallback is the OAuth usage API (429 backoff). So it updates live only while a Claude Code session runs with that status line.
