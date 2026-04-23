#!/bin/bash
#
# claude-statusline-pro installer
# Copies statusline.sh to ~/.claude/ and wires it into settings.json.
# Idempotent: re-running is safe.

set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$HOME/.claude"
TARGET="$CLAUDE_DIR/statusline.sh"
SETTINGS="$CLAUDE_DIR/settings.json"

# --- Preflight ---
command -v jq >/dev/null 2>&1 || { echo "error: jq is required. Install with: brew install jq"; exit 1; }
command -v awk >/dev/null 2>&1 || { echo "error: awk is required (should be present on macOS/Linux by default)."; exit 1; }

if [ ! -d "$CLAUDE_DIR" ]; then
    echo "error: $CLAUDE_DIR does not exist. Is Claude Code installed?"
    exit 1
fi

# --- Copy script ---
cp "$SCRIPT_DIR/statusline.sh" "$TARGET"
chmod +x "$TARGET"
echo "✓ copied statusline.sh to $TARGET"

# --- Wire into settings.json ---
if [ ! -f "$SETTINGS" ]; then
    echo '{}' > "$SETTINGS"
    echo "✓ created empty $SETTINGS"
fi

# Backup (suffixed with timestamp, never overwrites an existing backup)
BACKUP="$SETTINGS.bak.$(date +%Y%m%d-%H%M%S)"
cp "$SETTINGS" "$BACKUP"
echo "✓ backed up settings to $BACKUP"

# Set statusLine block (replaces any existing one)
tmp=$(mktemp)
jq '.statusLine = {type: "command", command: "bash ~/.claude/statusline.sh"}' "$SETTINGS" > "$tmp" && mv "$tmp" "$SETTINGS"
echo "✓ updated statusLine in $SETTINGS"

echo ""
echo "Done. Restart Claude Code to see the statusline."
echo ""
echo "Optional: set a custom directory prefix in your shell profile,"
echo "  export STATUSLINE_DIR_PREFIX=/src/"
echo "  (default: /Desarrollo/ — originally author's projects root)"
