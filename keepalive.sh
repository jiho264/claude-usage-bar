#!/bin/zsh
# Keeps the Claude Code login fresh while Claude Code itself is not in use.
# The usage API needs an access token (about 8 h) that only Claude Code refreshes, so a LaunchAgent
# runs this every few hours: one new session on Haiku that just sends "DO NOT ANSWER" (a tiny amount of usage;
# it also starts a 5-hour window if none is running). Nothing is saved as a session.
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
DIR="$HOME/.cache/claude-usage-bar"
LOG="$DIR/keepalive.log"
mkdir -p "$DIR/keepalive-cwd"
cd "$DIR/keepalive-cwd" || exit 1   # empty folder: no project files or CLAUDE.md get loaded

claude -p "DO NOT ANSWER" --model haiku --no-session-persistence >"$DIR/keepalive.out" 2>&1 &
pid=$!
( sleep 120; kill $pid 2>/dev/null ) &
watchdog=$!
wait $pid; rc=$?
kill $watchdog 2>/dev/null

reply=$(grep -v '^Warning' "$DIR/keepalive.out" | tr '\n' ' ' | head -c 60)
warn=$(grep '^Warning' "$DIR/keepalive.out" | head -1 | head -c 110)   # e.g. "this sign-in ends between ..."
echo "$(date '+%F %T') exit=$rc reply=[$reply] ${warn:+warn=[$warn]}" >> "$LOG"
tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
exit $rc
