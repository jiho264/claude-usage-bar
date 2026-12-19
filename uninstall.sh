#!/bin/zsh
LABEL=io.github.claude-usage-bar
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Applications/ClaudeUsageBar.app"
echo "uninstalled"
