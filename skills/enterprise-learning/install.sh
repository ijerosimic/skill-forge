#!/usr/bin/env bash
# install.sh — Set up enterprise-claude-learning
#
# Usage: bash install.sh [--uninstall]
#
# What this does:
#   1. Creates data directories under ~/.claude/enterprise-instincts/
#   2. Makes scripts executable
#   3. Copies command files to ~/.claude/commands/
#   4. Adds hook configuration to ~/.claude/settings.json
#      (backs up the existing file first)

set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
COMMANDS_DIR="$HOME/.claude/commands"
SETTINGS_FILE="$HOME/.claude/settings.json"
UNINSTALL=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --uninstall) UNINSTALL=true ;;
        *) ;;
    esac
    shift
done

# ── Dependency check ───────────────────────────────────────────────────────────
check_deps() {
    local missing=()
    command -v jq  &>/dev/null || missing+=("jq")
    command -v bc  &>/dev/null || missing+=("bc")
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "Error: missing required tools: ${missing[*]}"
        echo "Install with: brew install ${missing[*]}  (macOS)"
        echo "              apt install ${missing[*]}   (Ubuntu/Debian)"
        exit 1
    fi
}

# ── Install ────────────────────────────────────────────────────────────────────
install() {
    check_deps

    echo "Installing enterprise-claude-learning..."
    echo "  Skill directory : $SKILL_DIR"
    echo "  Data directory  : $INSTINCT_HOME"
    echo ""

    # 1. Create data directories
    mkdir -p \
        "$INSTINCT_HOME/observations" \
        "$INSTINCT_HOME/instincts/personal" \
        "$INSTINCT_HOME/instincts/inherited" \
        "$INSTINCT_HOME/projects"
    echo "✓ Created data directories"

    # 2. Make scripts executable
    chmod +x "$SKILL_DIR/hooks/observe.sh"
    chmod +x "$SKILL_DIR/scripts/"*.sh
    echo "✓ Made scripts executable"

    # 3. Copy command files
    mkdir -p "$COMMANDS_DIR"
    for cmd_file in "$SKILL_DIR/commands/"*.md; do
        [ -e "$cmd_file" ] || continue
        cp "$cmd_file" "$COMMANDS_DIR/"
        echo "  ✓ Installed command: $(basename "$cmd_file")"
    done
    echo "✓ Installed slash commands"

    # 4. Update settings.json hooks
    if [ ! -f "$SETTINGS_FILE" ]; then
        echo '{}' > "$SETTINGS_FILE"
    fi

    # Backup settings
    cp "$SETTINGS_FILE" "${SETTINGS_FILE}.bak"
    echo "✓ Backed up settings.json → settings.json.bak"

    local hook_cmd="$SKILL_DIR/hooks/observe.sh"

    # Check if hook is already registered
    if jq -e --arg cmd "$hook_cmd" \
        '.hooks.PreToolUse[]?.hooks[]? | select(.command == $cmd)' \
        "$SETTINGS_FILE" &>/dev/null 2>&1; then
        echo "✓ Hooks already registered (no change needed)"
    else
        # Add PreToolUse and PostToolUse hooks
        local updated
        updated=$(jq \
            --arg cmd "$hook_cmd" '
            .hooks.PreToolUse = ((.hooks.PreToolUse // []) + [{
                "matcher": "*",
                "hooks": [{"type": "command", "command": $cmd}]
            }]) |
            .hooks.PostToolUse = ((.hooks.PostToolUse // []) + [{
                "matcher": "*",
                "hooks": [{"type": "command", "command": $cmd}]
            }])
        ' "$SETTINGS_FILE")
        echo "$updated" > "$SETTINGS_FILE"
        echo "✓ Registered PreToolUse and PostToolUse hooks"
    fi

    echo ""
    echo "Installation complete."
    echo ""
    echo "Next steps:"
    echo "  1. Restart Claude Code for hooks to take effect"
    echo "  2. Work normally — patterns accumulate automatically"
    echo "  3. When you have 20+ observations, run /instinct-learn"
    echo "  4. View learned instincts with /instinct-status"
    echo "  5. Share with your team via /instinct-export"
    echo ""
    echo "Observations are stored in: $INSTINCT_HOME"
    echo "They contain NO file contents, paths, or code."
}

# ── Uninstall ──────────────────────────────────────────────────────────────────
uninstall() {
    echo "Uninstalling enterprise-claude-learning hooks..."

    local hook_cmd="$SKILL_DIR/hooks/observe.sh"

    if [ -f "$SETTINGS_FILE" ]; then
        cp "$SETTINGS_FILE" "${SETTINGS_FILE}.bak"
        local updated
        updated=$(jq \
            --arg cmd "$hook_cmd" '
            .hooks.PreToolUse = [
                .hooks.PreToolUse[]? |
                .hooks = [.hooks[]? | select(.command != $cmd)] |
                select(.hooks | length > 0)
            ] |
            .hooks.PostToolUse = [
                .hooks.PostToolUse[]? |
                .hooks = [.hooks[]? | select(.command != $cmd)] |
                select(.hooks | length > 0)
            ]
        ' "$SETTINGS_FILE")
        echo "$updated" > "$SETTINGS_FILE"
        echo "✓ Removed hooks from settings.json"
    fi

    # Remove command files
    for cmd_file in "$SKILL_DIR/commands/"*.md; do
        [ -e "$cmd_file" ] || continue
        local name
        name=$(basename "$cmd_file")
        rm -f "$COMMANDS_DIR/$name"
        echo "  ✓ Removed command: $name"
    done

    echo ""
    echo "Uninstalled. Data in $INSTINCT_HOME was NOT deleted."
    echo "To delete data: rm -rf $INSTINCT_HOME"
}

if [ "$UNINSTALL" = true ]; then
    uninstall
else
    install
fi
