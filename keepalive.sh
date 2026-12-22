#!/bin/zsh
# Keeps the Claude Code login fresh while Claude Code itself is not in use.
#
# The usage API needs an access token (about 8 h) that only Claude Code refreshes, and Claude Code only
# does so when the token is near expiry. This script looks first (read-only), and acts only when needed:
#   1. token valid for more than MARGIN_MIN minutes -> nothing to do (no network, no usage)
#   2. otherwise run `claude auth status`: no model call, no session, no usage
#   3. if the token is still near expiry, send one minimal message to Haiku (tiny usage), with every
#      tool, MCP server, skill and settings source turned off, in an empty folder, nothing saved
# Usage: keepalive.sh [--force]   (--force skips step 1, used by the widget after a 401)
# Logs only times and hours, never a token. The login itself (not the token) has a fixed end date that
# renewing does not move; it is read from `claude auth status` into $DIR/login_expires.
umask 077
export USER="${USER:-$(/usr/bin/id -un)}" LOGNAME="${LOGNAME:-$(/usr/bin/id -un)}"   # Claude Code looks its Keychain item up by this
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
DIR="$HOME/.cache/claude-usage-bar"
LOG="$DIR/keepalive.log"
MARGIN_MIN=90
mkdir -p "$DIR/keepalive-cwd" && chmod 700 "$DIR" "$DIR/keepalive-cwd"
cd "$DIR/keepalive-cwd" || exit 1   # empty folder: no project files or CLAUDE.md get loaded

# Minutes until the access token expires (negative = already expired); empty if it cannot be read.
token_minutes() {
  /usr/bin/security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null | /usr/bin/python3 -c '
import json, sys, time
try:
    print(int((json.load(sys.stdin)["claudeAiOauth"]["expiresAt"] / 1000 - time.time()) / 60))
except Exception:
    pass'
}

# Run a command with a time limit (macOS has no `timeout`).
run_limited() {
  local limit=$1; shift
  "$@" >"$DIR/keepalive.out" 2>&1 &
  local pid=$!
  ( sleep "$limit"; kill $pid 2>/dev/null ) &
  local wd=$!
  wait $pid; local rc=$?
  pkill -P $wd 2>/dev/null; kill $wd 2>/dev/null   # the sleep too, not only its subshell
  return $rc
}

log() { echo "$(date '+%F %T') $*" >> "$LOG"; tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"; }

before=$(token_minutes)
if [[ "$1" != "--force" && -n "$before" && "$before" -gt "$MARGIN_MIN" ]]; then
  log "skip: token valid for ${before} min"
  exit 0
fi

# Step 2: no model call.
run_limited 30 claude auth status; rc1=$?
login_end=$(grep -o '"loginExpiresAt": *"[^"]*"' "$DIR/keepalive.out" | sed 's/.*: *"//; s/"$//')
[[ -n "$login_end" ]] && echo "$login_end" > "$DIR/login_expires"
mid=$(token_minutes)

# Step 3: one minimal message, only if the token is still near expiry.
step="auth-status"
if [[ -z "$mid" || "$mid" -le "$MARGIN_MIN" ]]; then
  step="model-ping"
  run_limited 120 claude -p "DO NOT ANSWER" --model haiku --no-session-persistence \
    --tools "" --strict-mcp-config --disable-slash-commands --setting-sources ""
  rc2=$?
fi
after=$(token_minutes)

warn=$(grep '^Warning' "$DIR/keepalive.out" | head -1 | head -c 90)
rm -f "$DIR/keepalive.out"   # `auth status` output names the account: do not keep it
log "renew via=$step token_min=${before:-?}->${mid:-?}->${after:-?} auth_status_rc=$rc1 ping_rc=${rc2:--} login_end=${login_end:-?} ${warn:+warn=[$warn]}"
[[ -n "$after" && "$after" -gt "$MARGIN_MIN" ]]
