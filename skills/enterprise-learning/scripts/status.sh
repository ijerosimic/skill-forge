#!/usr/bin/env bash
# scripts/status.sh — Display learned instincts for current project + global
#
# Usage:
#   status.sh               Show project + global instincts
#   status.sh --global      Show only global instincts
#   status.sh --all         Show all projects' instincts
#   status.sh --json        Raw JSON output
#
# Requires: jq

set -uo pipefail

INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
SHOW_JSON=false
SHOW_ALL=false
SCOPE="project"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --json)   SHOW_JSON=true ;;
        --all)    SHOW_ALL=true ;;
        --global) SCOPE="global" ;;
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

confidence_bar() {
    local confidence="$1"
    local filled=$(echo "scale=0; $confidence * 10 / 1" | bc 2>/dev/null || echo "5")
    local bar=""
    for i in $(seq 1 10); do
        if [ "$i" -le "$filled" ]; then bar="${bar}█"; else bar="${bar}░"; fi
    done
    echo "$bar"
}

confidence_label() {
    local c="$1"
    if (( $(echo "$c >= 0.80" | bc -l 2>/dev/null || echo 0) )); then echo "strong"
    elif (( $(echo "$c >= 0.60" | bc -l 2>/dev/null || echo 0) )); then echo "moderate"
    elif (( $(echo "$c >= 0.40" | bc -l 2>/dev/null || echo 0) )); then echo "tentative"
    else echo "weak"
    fi
}

print_instinct() {
    local file="$1"
    [ -f "$file" ] || return

    if [ "$SHOW_JSON" = true ]; then
        jq '.' "$file"
        return
    fi

    local id trigger action domain confidence evidence updated
    id=$(jq -r '.id' "$file")
    trigger=$(jq -r '.trigger' "$file")
    action=$(jq -r '.action' "$file")
    domain=$(jq -r '.domain' "$file")
    confidence=$(jq -r '.confidence' "$file")
    evidence=$(jq -r '.evidence_count' "$file")
    updated=$(jq -r '.updated_at' "$file" | cut -c1-10)

    local bar label
    bar=$(confidence_bar "$confidence")
    label=$(confidence_label "$confidence")

    printf '  %-30s [%s] %s (%.2f — %s)\n' "$id" "$bar" "$domain" "$confidence" "$label"
    printf '    when: %s\n' "$trigger"
    printf '    do:   %s\n' "$action"
    printf '    evidence: %d observations  updated: %s\n' "$evidence" "$updated"
    echo ""
}

print_section() {
    local title="$1" dir="$2"
    [ -d "$dir" ] || return

    local files=("$dir"/*.json)
    [ -e "${files[0]}" ] || return

    printf '┌─ %s (%d instincts)\n' "$title" "${#files[@]}"

    # Group by domain
    local domains
    domains=$(for f in "${files[@]}"; do jq -r '.domain' "$f" 2>/dev/null; done | sort -u)

    while IFS= read -r domain; do
        printf '│\n│  [%s]\n' "$domain"
        for f in "${files[@]}"; do
            local d
            d=$(jq -r '.domain' "$f" 2>/dev/null || continue)
            [ "$d" = "$domain" ] && print_instinct "$f"
        done
    done <<< "$domains"

    printf '└─────────────────────────────────────────────\n\n'
}

# ── Main ───────────────────────────────────────────────────────────────────────
main() {
    command -v jq &>/dev/null || { echo "Error: jq is required."; exit 1; }
    command -v bc &>/dev/null || { echo "Error: bc is required."; exit 1; }

    local project_hash project_name obs_count

    project_hash=$(get_project_hash)

    if [ "$SHOW_JSON" = false ]; then
        printf '\n╔══ Enterprise Claude Instincts ══╗\n\n'
    fi

    # Project-scoped instincts
    if [ "$SCOPE" = "project" ] && [ "$project_hash" != "global" ]; then
        project_name=$(jq -r '.name // "unknown"' \
            "$INSTINCT_HOME/projects/$project_hash/project.json" 2>/dev/null || echo "unknown")
        obs_count=$(wc -l < "$INSTINCT_HOME/projects/$project_hash/observations/obs.jsonl" 2>/dev/null || echo "0")

        printf 'Project: %s [%s]  |  Observations: %s\n\n' \
            "$project_name" "$project_hash" "$obs_count"

        print_section "Project Instincts (auto-learned)" \
            "$INSTINCT_HOME/projects/$project_hash/instincts/personal"

        print_section "Project Instincts (imported)" \
            "$INSTINCT_HOME/projects/$project_hash/instincts/inherited"
    fi

    # Global instincts
    print_section "Global Instincts (auto-learned)" \
        "$INSTINCT_HOME/instincts/personal"

    print_section "Global Instincts (imported from team)" \
        "$INSTINCT_HOME/instincts/inherited"

    if [ "$SHOW_ALL" = true ] && [ -d "$INSTINCT_HOME/projects" ]; then
        printf '── Other Projects ──\n\n'
        for proj_dir in "$INSTINCT_HOME/projects"/*/; do
            local hash name
            hash=$(basename "$proj_dir")
            [ "$hash" = "$project_hash" ] && continue
            name=$(jq -r '.name // "unknown"' "$proj_dir/project.json" 2>/dev/null || echo "$hash")
            print_section "Project: $name" "$proj_dir/instincts/personal"
        done
    fi

    if [ "$SHOW_JSON" = false ]; then
        echo "Commands: /instinct-learn  /instinct-export  /instinct-import"
    fi
}

main "$@"
