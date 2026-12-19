# claude-usage-bar

A macOS menu bar widget that shows your Claude Code 5-hour usage limit.

- Two small lines in the menu bar:

  ```
  5h: 18% (↺1h15m)
  7d: 11% (↺4d11h)
  ```

  usage so far, and time left until the limit resets (`↺`). The percentage is green below 80 %, yellow below 90 %, red from 90 %.
- Refreshes every 5 seconds. Click for exact reset times.

It reads the OAuth token that Claude Code stores in your login Keychain (`Claude Code-credentials`), so you must be logged in to Claude Code. macOS asks once for Keychain access; choose "Always Allow".

## Install

```sh
./install.sh     # builds ~/Applications/ClaudeUsageBar.app and a LaunchAgent (starts at login)
./uninstall.sh
```

Requires Xcode command line tools (`swiftc`). Quick check without the UI: `~/Applications/ClaudeUsageBar.app/Contents/MacOS/ClaudeUsageBar --once`.

## Notes

The usage endpoint (`/api/oauth/usage`) is undocumented and may change. On HTTP 429 the widget pauses polling for the `Retry-After` time (at least 30 s) and keeps showing the last value dimmed.
