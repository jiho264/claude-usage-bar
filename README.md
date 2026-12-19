# claude-usage-bar

A macOS menu bar widget that shows your Claude Code 5-hour usage limit.

- Two small lines in the menu bar:

  ```
  5h: 18% (↺1h15m)
  7d: 11% (↺4d11h)
  ```

  usage so far, and time left until the limit resets (`↺`). The percentage is green below 80 %, yellow below 90 %, red from 90 %.
- Refreshes every 5 seconds. Click for exact reset times.

## Data source

1. **Claude Code status line (preferred, no network).** Claude Code passes `rate_limits` to your status line command on every refresh. Add this to the python part of your status line script, after `rl = d.get('rate_limits', {}) or {}` and the `r5_obj` / `r7_obj` lines:

   ```python
   import os, json, datetime
   try:
       if rl:
           cd = os.path.expanduser('~/.cache/claude-usage-bar')
           os.makedirs(cd, exist_ok=True)
           with open(cd + '/rate_limits.json.tmp', 'w') as f:
               json.dump({'five_hour': r5_obj, 'seven_day': r7_obj, 'ts': datetime.datetime.now().timestamp()}, f)
           os.replace(cd + '/rate_limits.json.tmp', cd + '/rate_limits.json')
   except Exception:
       pass
   ```

   The widget reads that file every 5 seconds. Values older than 2 minutes (no Claude Code session open) are ignored.
2. **Fallback: the usage API.** If the file is stale, the widget reads the OAuth token Claude Code keeps in your login Keychain (`Claude Code-credentials`) and queries `/api/oauth/usage`. This endpoint is undocumented and rate limited: on HTTP 429 the widget pauses for `Retry-After` and keeps the last value dimmed. macOS asks once for Keychain access; choose "Always Allow".

The last good value is also cached, so a restart does not blank the widget.

## Install

```sh
./install.sh     # builds ~/Applications/ClaudeUsageBar.app and a LaunchAgent (starts at login)
./uninstall.sh
```

Requires Xcode command line tools (`swiftc`). Quick check without the UI: `~/Applications/ClaudeUsageBar.app/Contents/MacOS/ClaudeUsageBar --once`.

## Notes

The usage endpoint (`/api/oauth/usage`) is undocumented and may change. On HTTP 429 the widget pauses polling for the `Retry-After` time (at least 30 s) and keeps showing the last value dimmed.
