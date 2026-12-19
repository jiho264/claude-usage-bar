# claude-usage-bar

macOS menu bar app (single Swift file, `Sources/main.swift`) that polls Claude Code usage every 5 s and shows the 5-hour and 7-day usage with time to reset as two small text lines.

- **Public** git repo (jiho264/claude-usage-bar): no private data; commits use the GitHub noreply identity set in the repo's local git config. Push after every commit.
- Live copy: `~/Applications/ClaudeUsageBar.app`, started by LaunchAgent `io.github.claude-usage-bar` (`~/Library/LaunchAgents`).
- Change + test: edit `Sources/main.swift`, run `./install.sh` (rebuilds and restarts), then check `ClaudeUsageBar --once` prints a usage and look at the menu bar.
- Token comes from Keychain item `Claude Code-credentials`; never log or write it.
- Data: primary source is `~/.cache/claude-usage-bar/rate_limits.json`, written by the user's status line script (`~/.claude/statusline-command.sh`, outside this repo); fallback is the OAuth usage API (rate limited, 429 backoff).
