#!/usr/bin/env bash
# scripts/import.sh — Import team instincts with deduplication
#
# Merges team instincts into the inherited store.
# Never overwrites a local instinct with higher confidence.
# Never touches raw observations.
#
# Usage:
#   import.sh team-instincts.json         Import to global inherited store
#   import.sh team-instincts.json --project  Import to current project
#   import.sh team-instincts.json --dry-run  Preview without writing
#   import.sh team-instincts.json --force    Overwrite even if local has higher confidence
#
# Requires: jq

set -uo pipefail

INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
INPUT_FILE=""
TARGET="global"
DRY_RUN=false
FORCE=false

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

# ── Main ───────────────────────────────────────────────────────────────────────
main() {
    command -v jq &>/dev/null || { echo "Error: jq is required." >&2; exit 1; }
    command -v bc &>/dev/null || { echo "Error: bc is required." >&2; exit 1; }

    # Validate file format
    local schema
    schema=$(jq -r '.schema // ""' "$INPUT_FILE" 2>/dev/null || echo "")
    [ "$schema" = "enterprise-claude-instincts" ] || {
        echo "Error: file does not look like an enterprise-claude-instincts export." >&2
        echo "       Expected schema: enterprise-claude-instincts" >&2
        exit 1
    }

    local version count exported_at
    version=$(jq -r '.version // "unknown"' "$INPUT_FILE")
    count=$(jq -r '.count // 0' "$INPUT_FILE")
    exported_at=$(jq -r '.exported_at // "unknown"' "$INPUT_FILE" | cut -c1-10)

    printf 'Import file: %s (v%s, %d instincts, exported %s)\n' \
        "$INPUT_FILE" "$version" "$count" "$exported_at"

    # Determine target directory
    local target_dir
    if [ "$TARGET" = "project" ]; then
        local project_hash
        project_hash=$(get_project_hash)
        [ "$project_hash" = "global" ] && {
            echo "Error: Not inside a git project. Use --project only from a project directory." >&2
            exit 1
        }
        target_dir="$INSTINCT_HOME/projects/$project_hash/instincts/inherited"
    else
        target_dir="$INSTINCT_HOME/instincts/inherited"
    fi

    if [ "$DRY_RUN" = false ]; then
        mkdir -p "$target_dir"
    fi

    # Process each instinct
    local imported=0 skipped=0 updated=0

    while IFS= read -r instinct; do
        local id trigger action domain confidence
        id=$(echo "$instinct" | jq -r '.id // ""')
        trigger=$(echo "$instinct" | jq -r '.trigger // ""')
        action=$(echo "$instinct" | jq -r '.action // ""')
        domain=$(echo "$instinct" | jq -r '.domain // "workflow"')
        confidence=$(echo "$instinct" | jq -r '.confidence // 0.40')

        [ -n "$id" ] || continue

        local target_file="$target_dir/${id}.json"

        # Check for existing instinct (in both inherited and personal stores)
        local personal_file existing_confidence="0"
        personal_file=$(dirname "$target_dir")/personal/"${id}.json"

        if [ -f "$target_file" ]; then
            existing_confidence=$(jq -r '.confidence // 0' "$target_file" 2>/dev/null || echo "0")
        elif [ -f "$personal_file" ]; then
            existing_confidence=$(jq -r '.confidence // 0' "$personal_file" 2>/dev/null || echo "0")
        fi

        # Skip if local has equal or higher confidence (unless --force)
        if [ "$FORCE" = false ] && \
           (( $(echo "$existing_confidence >= $confidence" | bc -l 2>/dev/null || echo 0) )) && \
           [ "$existing_confidence" != "0" ]; then
            printf '  skip:   %-30s (local: %.2f >= import: %.2f)\n' \
                "$id" "$existing_confidence" "$confidence"
            (( skipped++ )) || true
            continue
        fi

        # Compute merged confidence: weighted average if existing, else use imported
        local final_confidence="$confidence"
        if [ "$existing_confidence" != "0" ] && [ "$FORCE" = false ]; then
            final_confidence=$(echo "scale=2; ($existing_confidence + $confidence) / 2" | bc 2>/dev/null || echo "$confidence")
        fi

        if [ "$DRY_RUN" = true ]; then
            if [ "$existing_confidence" != "0" ]; then
                printf '  update: %-30s (%.2f → %.2f merged)\n' "$id" "$existing_confidence" "$final_confidence"
                (( updated++ )) || true
            else
                printf '  import: %-30s (confidence: %.2f)\n' "$id" "$final_confidence"
                (( imported++ )) || true
            fi
            continue
        fi

        # Write instinct
        local now
        now=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "unknown")

        if [ -f "$target_file" ]; then
            jq --arg now "$now" --argjson conf "$final_confidence" \
                '.confidence = $conf | .updated_at = $now | .scope = "imported"' \
                "$target_file" > "${target_file}.tmp" && mv "${target_file}.tmp" "$target_file"
            printf '  updated: %-30s (confidence: %.2f)\n' "$id" "$final_confidence"
            (( updated++ )) || true
        else
            echo "$instinct" | jq --arg now "$now" --argjson conf "$final_confidence" \
                '. + {scope: "imported", confidence: $conf, updated_at: $now, created_at: $now}' \
                > "$target_file"
            printf '  imported: %-30s (confidence: %.2f)\n' "$id" "$final_confidence"
            (( imported++ )) || true
        fi

    done < <(jq -c '.instincts[]' "$INPUT_FILE" 2>/dev/null)

    echo ""
    if [ "$DRY_RUN" = true ]; then
        printf 'Dry run complete — nothing written.\n'
        printf 'Would import: %d  update: %d  skip: %d\n' "$imported" "$updated" "$skipped"
    else
        printf 'Done. Imported: %d  Updated: %d  Skipped: %d\n' "$imported" "$updated" "$skipped"
        printf 'Target: %s\n' "$target_dir"
    fi
}

main "$@"
