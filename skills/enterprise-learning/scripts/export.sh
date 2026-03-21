#!/usr/bin/env bash
# scripts/export.sh — Export instincts for team sharing
#
# By default exports only GLOBAL instincts (safe to share).
# Project-scoped instincts require --include-project (your responsibility).
# Raw observations are NEVER exported.
#
# Usage:
#   export.sh                        Export global instincts to stdout
#   export.sh -o team-instincts.json Write to file
#   export.sh --include-project      Also include current project instincts
#   export.sh --domain workflow      Filter by domain
#   export.sh --min-confidence 0.60  Filter by confidence threshold
#
# Requires: jq

set -uo pipefail

INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
OUTPUT_FILE=""
INCLUDE_PROJECT=false
DOMAIN_FILTER=""
MIN_CONFIDENCE="0.50"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -o|--output)          OUTPUT_FILE="${2:-}"; shift ;;
        --include-project)    INCLUDE_PROJECT=true ;;
        --domain)             DOMAIN_FILTER="${2:-}"; shift ;;
        --min-confidence)     MIN_CONFIDENCE="${2:-0.50}"; shift ;;
        *) ;;
    esac
    shift
done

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

collect_instincts() {
    local dir="$1"
    [ -d "$dir" ] || return

    local domain_filter="$2"
    local min_conf="$3"

    for f in "$dir"/*.json; do
        [ -e "$f" ] || continue

        # Apply domain filter
        if [ -n "$domain_filter" ]; then
            local d
            d=$(jq -r '.domain // ""' "$f" 2>/dev/null || echo "")
            [ "$d" = "$domain_filter" ] || continue
        fi

        # Apply confidence filter
        local c
        c=$(jq -r '.confidence // 0' "$f" 2>/dev/null || echo "0")
        if ! (( $(echo "$c >= $min_conf" | bc -l 2>/dev/null || echo 0) )); then
            continue
        fi

        # Emit instinct — strip any internal project hash from scope field for privacy
        jq -c '. | .scope = if .scope == "project" then "imported" else .scope end' "$f" 2>/dev/null
    done
}

# ── Main ───────────────────────────────────────────────────────────────────────
main() {
    command -v jq &>/dev/null || { echo "Error: jq is required." >&2; exit 1; }
    command -v bc &>/dev/null || { echo "Error: bc is required." >&2; exit 1; }

    local instincts=()
    local project_hash

    # Collect global instincts
    while IFS= read -r line; do
        instincts+=("$line")
    done < <(collect_instincts "$INSTINCT_HOME/instincts/personal" "$DOMAIN_FILTER" "$MIN_CONFIDENCE")

    # Optionally include project instincts
    if [ "$INCLUDE_PROJECT" = true ]; then
        project_hash=$(get_project_hash)
        if [ "$project_hash" != "global" ]; then
            fprintf 'Including project instincts (scope will be marked "imported" in export).\n' >&2
            while IFS= read -r line; do
                instincts+=("$line")
            done < <(collect_instincts \
                "$INSTINCT_HOME/projects/$project_hash/instincts/personal" \
                "$DOMAIN_FILTER" "$MIN_CONFIDENCE")
        else
            echo "Warning: Not in a git project; no project instincts to include." >&2
        fi
    fi

    if [ "${#instincts[@]}" -eq 0 ]; then
        echo "No instincts match the export criteria." >&2
        exit 0
    fi

    # Build export envelope
    local exported_by
    exported_by=$(git config user.email 2>/dev/null || echo "unknown")
    # Hash the email for privacy — share identity without exposing PII
    exported_by=$(hash_value "$exported_by")

    local payload
    payload=$(printf '%s\n' "${instincts[@]}" | jq -sc \
        --arg version "1.0" \
        --arg exported_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg exported_by "$exported_by" \
        --argjson count "${#instincts[@]}" '
    {
        schema: "enterprise-claude-instincts",
        version: $version,
        exported_at: $exported_at,
        exported_by: $exported_by,
        count: $count,
        instincts: .
    }')

    # Output
    if [ -n "$OUTPUT_FILE" ]; then
        echo "$payload" > "$OUTPUT_FILE"
        printf 'Exported %d instincts to %s\n' "${#instincts[@]}" "$OUTPUT_FILE" >&2
    else
        echo "$payload"
    fi
}

main "$@"
