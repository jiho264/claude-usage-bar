#!/bin/zsh
# Build ClaudeUsageBar.app, install it to ~/Applications and register a LaunchAgent
# so it starts at login and is restarted if it dies.
set -euo pipefail
cd "${0:A:h}"

NAME=ClaudeUsageBar
LABEL=io.github.claude-usage-bar
APP="$HOME/Applications/$NAME.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/$NAME" Sources/main.swift

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/$NAME</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict></plist>
EOF

launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
# bootout is asynchronous: retry bootstrap until the old instance is gone
for i in 1 2 3 4 5; do
  sleep 1
  launchctl bootstrap "gui/$UID" "$PLIST" 2>/dev/null && break
  [ $i -eq 5 ] && { echo "bootstrap failed" >&2; exit 1; }
done
# Token keep-alive: hourly local check (no network); only when the token is near expiry it asks Claude Code to renew it (see keepalive.sh)
KLABEL=$LABEL.keepalive
KDIR="$HOME/.local/share/claude-usage-bar"
KPLIST="$HOME/Library/LaunchAgents/$KLABEL.plist"
mkdir -p "$KDIR" "$HOME/.cache/claude-usage-bar"
chmod 700 "$KDIR" "$HOME/.cache/claude-usage-bar"
cp keepalive.sh "$KDIR/keepalive.sh"
chmod +x "$KDIR/keepalive.sh"
cat > "$KPLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$KLABEL</string>
  <key>ProgramArguments</key><array><string>/bin/zsh</string><string>$KDIR/keepalive.sh</string></array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>3600</integer>
  <key>ProcessType</key><string>Background</string>
</dict></plist>
EOF
launchctl bootout "gui/$UID/$KLABEL" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$UID" "$KPLIST"
echo "installed: $APP (LaunchAgent $LABEL) + keep-alive (LaunchAgent $KLABEL, hourly check)"
