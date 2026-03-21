#!/usr/bin/env bash
# hooks/observe.sh — Privacy-safe session observer
#
# PRIVACY GUARANTEE: This script NEVER stores file contents, file paths,
# search patterns, prompts, or command arguments. Only tool names,
# command categories, event types, and outcomes are recorded.
#
# Requires: jq

set -uo pipefail

# ── Configuration ──────────────────────────────────────────────────────────────
SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="$SKILL_DIR/config.json"
INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
MAX_OBS_AGE_DAYS=$(jq -r '.observations.max_age_days // 7' "$CONFIG_FILE" 2>/dev/null || echo "7")
ERROR_LOG="$INSTINCT_HOME/hooks-error.log"

# ── Helpers ────────────────────────────────────────────────────────────────────
log_error() {
    mkdir -p "$(dirname "$ERROR_LOG")" 2>/dev/null || true
    printf '[%s] observe.sh: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo 'unknown')" "$*" \
        >> "$ERROR_LOG" 2>/dev/null || true
}

hash_value() {
    # Try GNU sha256sum, then BSD shasum, then fallback
    echo -n "$1" | sha256sum 2>/dev/null | cut -c1-12 || \
    echo -n "$1" | shasum -a 256 2>/dev/null | cut -c1-12 || \
    echo "unknown"
}

get_project_hash() {
    local hash=""
    # Priority 1: Explicit env var
    if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
        hash_value "$CLAUDE_PROJECT_DIR"
        return
    fi
    # Priority 2: Git remote URL (portable across machines)
    local remote
    remote=$(git remote get-url origin 2>/dev/null || echo "")
    if [ -n "$remote" ]; then
        hash_value "$remote"
        return
    fi
    # Priority 3: Repo root path (machine-local)
    local root
    root=$(git rev-parse --show-toplevel 2>/dev/null || echo "")
    if [ -n "$root" ]; then
        hash_value "$root"
        return
    fi
    echo "global"
}

# Categorize bash commands without storing the actual command.
# Only the first two tokens are examined — the full command is discarded.
categorize_bash() {
    local cmd="$1"
    case "$cmd" in
        git\ *|"git")                                    echo "git" ;;
        npm\ *|npx\ *|yarn\ *|pnpm\ *)                  echo "node-pkg" ;;
        pytest*|"python -m pytest"*|jest*|vitest* \
        |"cargo test"*|"go test"*|"dotnet test"*)        echo "test" ;;
        docker\ *|kubectl\ *|helm\ *|podman\ *)          echo "container" ;;
        make\ *|cmake\ *|gradle*|mvn\ *|"dotnet build"*) echo "build" ;;
        curl\ *|wget\ *|http\ *)                         echo "http" ;;
        ssh\ *|scp\ *|rsync\ *)                          echo "remote" ;;
        *)                                               echo "shell" ;;
    esac
}

purge_old_observations() {
    local obs_file="$1"
    [ -f "$obs_file" ] || return

    local cutoff
    cutoff=$(date -u -d "${MAX_OBS_AGE_DAYS} days ago" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || \
             date -u -v-"${MAX_OBS_AGE_DAYS}"d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "")
    [ -n "$cutoff" ] || return

    local tmp
    tmp=$(mktemp "${obs_file}.purge.XXXXXX") || return
    jq -c --arg cutoff "$cutoff" 'select(.ts >= $cutoff)' "$obs_file" > "$tmp" 2>/dev/null \
        && mv "$tmp" "$obs_file" \
        || rm -f "$tmp"
}

# ── Main ───────────────────────────────────────────────────────────────────────
main() {
    command -v jq &>/dev/null || exit 0  # Silent exit — never break Claude

    local input
    input=$(cat) || { log_error "Failed to read stdin"; exit 0; }

    # Detect hook type: PostToolUse payloads contain tool_output
    local event_type
    if echo "$input" | jq -e '.tool_output' &>/dev/null 2>&1; then
        event_type="post"
    else
        event_type="pre"
    fi

    # Extract tool name
    local tool_name
    tool_name=$(echo "$input" | jq -r '.tool_name // "unknown"' 2>/dev/null) \
        || { log_error "Failed to parse tool_name"; exit 0; }

    # Hash session ID — linkable within a session, not externally traceable
    local session_raw session_id
    session_raw=$(echo "$input" | jq -r '.session_id // "unknown"' 2>/dev/null || echo "unknown")
    session_id=$(hash_value "$session_raw")

    # Determine category — no content stored
    local category
    if [ "$tool_name" = "Bash" ]; then
        # Extract first two tokens only, discard everything else
        local cmd_prefix
        cmd_prefix=$(echo "$input" | jq -r '.tool_input.command // ""' 2>/dev/null \
            | head -c 80 | awk '{print $1, $2}')
        category=$(categorize_bash "$cmd_prefix")
    else
        category="$tool_name"
    fi

    # Outcome (PostToolUse only)
    local outcome="null"
    if [ "$event_type" = "post" ]; then
        local has_error
        has_error=$(echo "$input" | jq -r '
            if (.tool_output | type) == "object" and (.tool_output.error // false) then "error"
            elif (.tool_output | type) == "string" and test("Error:|error:|failed|FAILED"; "g") then "error"
            else "success"
            end
        ' 2>/dev/null || echo "unknown")
        outcome="\"$has_error\""
    fi

    # Project scope
    local project_hash
    project_hash=$(get_project_hash)

    # Observation file path
    local obs_dir obs_file
    if [ "$project_hash" = "global" ]; then
        obs_dir="$INSTINCT_HOME/observations"
    else
        obs_dir="$INSTINCT_HOME/projects/$project_hash/observations"
    fi
    obs_file="$obs_dir/obs.jsonl"
    mkdir -p "$obs_dir" || { log_error "Cannot create: $obs_dir"; exit 0; }

    # Register project name if new
    local project_name_file="$INSTINCT_HOME/projects/$project_hash/project.json"
    if [ "$project_hash" != "global" ] && [ ! -f "$project_name_file" ]; then
        mkdir -p "$(dirname "$project_name_file")"
        local repo_name
        repo_name=$(basename "$(git rev-parse --show-toplevel 2>/dev/null || echo 'unknown')")
        printf '{"hash":"%s","name":"%s","first_seen":"%s"}\n' \
            "$project_hash" "$repo_name" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
            > "$project_name_file" 2>/dev/null || true
    fi

    # Build sanitized record
    local timestamp record
    timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "unknown")
    record=$(printf '{"ts":"%s","tool":"%s","cat":"%s","evt":"%s","outcome":%s,"sid":"%s","proj":"%s"}' \
        "$timestamp" "$tool_name" "$category" "$event_type" "$outcome" "$session_id" "$project_hash")

    # Atomic append via temp file
    local tmp
    tmp=$(mktemp "${obs_file}.XXXXXX") || { log_error "Cannot mktemp"; exit 0; }
    printf '%s\n' "$record" > "$tmp"
    cat "$tmp" >> "$obs_file" 2>/dev/null || true
    rm -f "$tmp"

    # Periodic purge: ~1% of calls (avoids overhead on every call)
    if [ $((RANDOM % 100)) -eq 0 ]; then
        purge_old_observations "$obs_file"
    fi
}

{ main "$@"; } 2>/dev/null || true
