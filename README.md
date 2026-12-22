# claude-usage-bar

A macOS menu bar widget that shows your Claude Code 5-hour usage limit.

- Two columns in the menu bar, usage on top and time left until the limit resets below:

  ```
  5h:18%  7d:11%
  1h 15m  4d 11h
  ```

  The percentage is green below 80 %, yellow below 90 %, red from 90 %.
- Refreshes every 30 seconds; the colons blink while the numbers are current, and the widget dims after a minute without an answer. Click for bars and exact reset times.

## Data source

The widget reads the OAuth token Claude Code keeps in your login Keychain (`Claude Code-credentials`, read only) and queries `/api/oauth/usage`. macOS may ask once for Keychain access; choose "Always Allow". An hourly LaunchAgent (`keepalive.sh`) asks Claude Code to renew the token when it is about to expire, so the widget keeps working while you are not using Claude Code.

The last good value is cached, so a restart does not blank the widget.

## Install

```sh
./install.sh     # builds ~/Applications/ClaudeUsageBar.app and a LaunchAgent (starts at login)
./uninstall.sh
```

Requires Xcode command line tools (`swiftc`). Quick check without the UI: `~/Applications/ClaudeUsageBar.app/Contents/MacOS/ClaudeUsageBar --once`.

## Notes

The usage endpoint (`/api/oauth/usage`) is undocumented and may change. On HTTP 429 the widget pauses polling for the `Retry-After` time (5 minutes if none is given) and keeps showing the last value dimmed.
