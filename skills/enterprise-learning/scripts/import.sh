#!/usr/bin/env bash
# scripts/import.sh — Import team instincts with deduplication
#
# Merges team instincts into the inherited store.
# Never overwrites a local instinct with higher confidence.
# Never touches raw observations.
#
# Usage:
#   import.sh team-instincts.json           Import to global inherited store
#   import.sh team-instincts.json --project Import to current project
#   import.sh team-instincts.json --dry-run Preview without writing
#   import.sh team-instincts.json --force   Overwrite even if local is higher confidence
#
# Requires: jq

set -uo pipefail

INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
INPUT_FILE=""
TARGET="global"
DRY_RUN=false
FORCE=false

VALID_DOMAINS="workflow testing git debugging code-style"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --project)  TARGET="project" ;;
        --dry-run)  DRY_RUN=true ;;
        --force)    FORCE=true ;;
        -*)         echo "Unknown option: $1" >&2; exit 1 ;;
        *)          INPUT_FILE="$1" ;;
    esac
    shift
done

[ -n "$INPUT_FILE" ] || { echo "Usage: import.sh <file.json> [--project] [--dry-run] [--force]" >&2; exit 1; }
[ -f "$INPUT_FILE" ] || { echo "Error: file not found: $INPUT_FILE" >&2; exit 1; }

# ── Helpers ────────────────────────────────────────────────────────────────────
hash_value() {
    echo -n "$1" | sha256sum 2>/dev/null | cut -c1-12 || \
    echo -n "$1" | shasum -a 256 2>/dev/null | cut -c1-12 || \
    echo "unknown"
}

get_project_hash() {
    [ -n "${CLAUDE_PROJECT_DIR:-}" ] && { hash_value "$CLAUDE_PROJECT_DIR"; return; }
    local remote
    remote=$(git remote get-url origin 2>/dev/null || echo "")
    [ -n "$remote" ] && { hash_value "$remote"; return; }
    local root
    root=$(git rev-parse --show-toplevel 2>/dev/null || echo "")
    [ -n "$root" ] && { hash_value "$root"; return; }
    echo "global"
}

# Compare two floats using jq — no bc dependency
jq_gte() { jq -en --argjson a "$1" --argjson b "$2" '$a >= $b' &>/dev/null; }
jq_avg() { jq -rn --argjson a "$1" --argjson b "$2" '($a + $b) / 2 | . * 100 | round / 100'; }

# ── Main ───────────────────────────────────────────────────────────────────────
main() {
    command -v jq &>/dev/null || { echo "Error: jq is required." >&2; exit 1; }

    # Validate file format
    local schema
    schema=$(jq -r '.schema // ""' "$INPUT_FILE" 2>/dev/null || echo "")
    [ "$schema" = "enterprise-claude-instincts" ] || {
        echo "Error: not a valid enterprise-claude-instincts export file." >&2
        exit 1
    }

    local version count exported_at
    version=$(jq -r '.version // "unknown"' "$INPUT_FILE")
    count=$(jq -r '.count // 0' "$INPUT_FILE")
    exported_at=$(jq -r '.exported_at // "unknown"' "$INPUT_FILE" | cut -c1-10)

    printf 'Import file: %s (v%s, %d instincts, exported %s)\n' \
        "$INPUT_FILE" "$version" "$count" "$exported_at"

    # Determine target directory
    local target_dir instincts_base
    if [ "$TARGET" = "project" ]; then
        local project_hash
        project_hash=$(get_project_hash)
        [ "$project_hash" = "global" ] && {
            echo "Error: not inside a git project. Use --project from a project directory." >&2
            exit 1
        }
        instincts_base="$INSTINCT_HOME/projects/$project_hash/instincts"
    else
        instincts_base="$INSTINCT_HOME/instincts"
    fi
    target_dir="$instincts_base/inherited"
    local personal_dir="$instincts_base/personal"

    [ "$DRY_RUN" = false ] && mkdir -p "$target_dir"

    local imported=0 skipped=0 updated=0

    while IFS= read -r instinct; do
        local id trigger action domain confidence

        id=$(echo "$instinct"         | jq -r '.id // ""')
        trigger=$(echo "$instinct"    | jq -r '.trigger // ""')
        action=$(echo "$instinct"     | jq -r '.action // ""')
        domain=$(echo "$instinct"     | jq -r '.domain // "workflow"')
        confidence=$(echo "$instinct" | jq -r '.confidence // 0.40')

        # ── Input validation ───────────────────────────────────────────────────

        # id: required, lowercase alphanumeric + hyphens only (prevents path traversal)
        if [[ -z "$id" || ! "$id" =~ ^[a-z0-9-]+$ ]]; then
            printf '  skip:   invalid id "%s"\n' "$id" >&2
            continue
        fi

        # trigger and action: required
        if [ -z "$trigger" ] || [ -z "$action" ]; then
            printf '  skip:   %s — missing trigger or action\n' "$id" >&2
            continue
        fi

        # confidence: must be a number in [0.0, 1.0]
        if ! jq -en --argjson c "$confidence" '$c >= 0 and $c <= 1' &>/dev/null 2>&1; then
            printf '  skip:   %s — confidence out of range (%s)\n' "$id" "$confidence" >&2
            continue
        fi

        # domain: must be one of the allowed values, default to workflow if not
        if ! echo "$VALID_DOMAINS" | grep -qw "$domain"; then
            domain="workflow"
        fi

        # ── Merge logic ────────────────────────────────────────────────────────

        local target_file="$target_dir/${id}.json"
        local personal_file="$personal_dir/${id}.json"
        local existing_confidence="0"

        if [ -f "$target_file" ]; then
            existing_confidence=$(jq -r '.confidence // 0' "$target_file" 2>/dev/null || echo "0")
        elif [ -f "$personal_file" ]; then
            existing_confidence=$(jq -r '.confidence // 0' "$personal_file" 2>/dev/null || echo "0")
        fi

        # Skip if local confidence is already equal or higher (unless --force)
        if [ "$FORCE" = false ] && [ "$existing_confidence" != "0" ] && \
           jq_gte "$existing_confidence" "$confidence"; then
            printf '  skip:   %-30s (local %.2f >= import %.2f)\n' \
                "$id" "$existing_confidence" "$confidence"
            skipped=$((skipped + 1))
            continue
        fi

        # Merge confidence: weighted average if existing, else use imported value
        local final_confidence="$confidence"
        if [ "$existing_confidence" != "0" ] && [ "$FORCE" = false ]; then
            final_confidence=$(jq_avg "$existing_confidence" "$confidence")
        fi

        if [ "$DRY_RUN" = true ]; then
            if [ "$existing_confidence" != "0" ]; then
                printf '  update: %-30s (%.2f → %.2f merged)\n' "$id" "$existing_confidence" "$final_confidence"
                updated=$((updated + 1))
            else
                printf '  import: %-30s (confidence: %.2f)\n' "$id" "$final_confidence"
                imported=$((imported + 1))
            fi
            continue
        fi

        local now
        now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

        if [ -f "$target_file" ]; then
            jq --arg now "$now" --argjson conf "$final_confidence" \
                '.confidence = $conf | .updated_at = $now | .scope = "imported"' \
                "$target_file" > "${target_file}.tmp" \
                && mv "${target_file}.tmp" "$target_file" \
                || { printf '  error:  failed to update %s\n' "$id" >&2; continue; }
            printf '  updated: %-30s (confidence: %.2f)\n' "$id" "$final_confidence"
            updated=$((updated + 1))
        else
            echo "$instinct" | jq --arg now "$now" --argjson conf "$final_confidence" \
                --arg domain "$domain" \
                '. + {scope: "imported", confidence: $conf, domain: $domain, updated_at: $now, created_at: $now}' \
                > "$target_file" \
                || { printf '  error:  failed to write %s\n' "$id" >&2; continue; }
            printf '  imported: %-30s (confidence: %.2f)\n' "$id" "$final_confidence"
            imported=$((imported + 1))
        fi

    done < <(jq -c '.instincts[]' "$INPUT_FILE" 2>/dev/null)

    echo ""
    if [ "$DRY_RUN" = true ]; then
        printf 'Dry run — nothing written. Would import: %d  update: %d  skip: %d\n' \
            "$imported" "$updated" "$skipped"
    else
        printf 'Done. Imported: %d  Updated: %d  Skipped: %d\n' \
            "$imported" "$updated" "$skipped"
    fi
}

main "$@"
