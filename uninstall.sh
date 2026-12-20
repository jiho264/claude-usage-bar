#!/bin/zsh
LABEL=io.github.claude-usage-bar
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
launchctl bootout "gui/$UID/$LABEL.keepalive" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.keepalive.plist"
rm -rf "$HOME/.local/share/claude-usage-bar"
rm -rf "$HOME/Applications/ClaudeUsageBar.app"
echo "uninstalled"
