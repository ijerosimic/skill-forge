#!/usr/bin/env bash
# scripts/learn.sh — LLM-based instinct learning via claude CLI
#
# Only analyzes observations since the last run (watermark).
# This keeps token usage low and avoids re-learning from stale data.
#
# Usage:
#   learn.sh                  Analyze new observations for current project
#   learn.sh --global         Analyze new global (cross-project) observations
#   learn.sh --min-obs N      Minimum new observations required (default: 20)
#   learn.sh --force          Analyze even if below min-obs threshold
#
# Requires: jq, claude CLI

set -uo pipefail

INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
MIN_OBS=20
SCOPE="project"
FORCE=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --global)  SCOPE="global" ;;
        --force)   FORCE=true ;;
        --min-obs) MIN_OBS="${2:-20}"; shift ;;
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

upsert_instinct() {
    local id="$1" trigger="$2" action="$3" domain="$4" scope="$5" confidence="$6"

    local instinct_dir
    if [ "$scope" = "global" ]; then
        instinct_dir="$INSTINCT_HOME/instincts/personal"
    else
        instinct_dir="$INSTINCT_HOME/projects/$scope/instincts/personal"
    fi
    mkdir -p "$instinct_dir"

    local file="$instinct_dir/${id}.json"
    local now
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

    if [ -f "$file" ]; then
        local updated
        updated=$(jq --arg now "$now" --argjson conf "$confidence" '
            .evidence_count += 1 |
            .confidence = ([($conf + .confidence) / 2, 0.90] | min) |
            .updated_at = $now
        ' "$file") || return
        echo "$updated" > "$file"
        printf '  updated: %s (confidence: %s)\n' "$id" "$(jq -r '.confidence' "$file")"
    else
        jq -n \
            --arg id "$id" \
            --arg trigger "$trigger" \
            --arg action "$action" \
            --arg domain "$domain" \
            --arg scope_label "$([ "$scope" = 'global' ] && echo 'global' || echo 'project')" \
            --argjson confidence "$confidence" \
            --arg now "$now" '{
                id: $id, trigger: $trigger, action: $action,
                domain: $domain, scope: $scope_label,
                confidence: $confidence, evidence_count: 1,
                created_at: $now, updated_at: $now
            }' > "$file"
        printf '  created: %s (confidence: %.2f)\n' "$id" "$confidence"
    fi
}

# ── Main ───────────────────────────────────────────────────────────────────────
main() {
    command -v jq     &>/dev/null || { echo "Error: jq is required.";      exit 1; }
    command -v claude &>/dev/null || { echo "Error: claude CLI not found."; exit 1; }

    local obs_file scope_key

    if [ "$SCOPE" = "global" ]; then
        obs_file="$INSTINCT_HOME/observations/obs.jsonl"
        scope_key="global"
        printf 'Scope: global\n'
    else
        local project_hash
        project_hash=$(get_project_hash)
        if [ "$project_hash" = "global" ]; then
            echo "Not inside a git project. Use --global for cross-project analysis."
            exit 1
        fi
        obs_file="$INSTINCT_HOME/projects/$project_hash/observations/obs.jsonl"
        scope_key="$project_hash"
        local project_name
        project_name=$(jq -r '.name // "unknown"' \
            "$INSTINCT_HOME/projects/$project_hash/project.json" 2>/dev/null || echo "unknown")
        printf 'Scope: project [%s / %s]\n' "$project_hash" "$project_name"
    fi

    [ -f "$obs_file" ] || { echo "No observations found."; exit 0; }

    # ── Watermark: only analyze observations since last run ─────────────────────
    local watermark_file watermark=""
    watermark_file="$(dirname "$obs_file")/.last_analyzed"
    [ -f "$watermark_file" ] && watermark=$(cat "$watermark_file")

    local sequences obs_label
    if [ -n "$watermark" ]; then
        local new_obs_count
        new_obs_count=$(jq -sc --arg wm "$watermark" '[.[] | select(.ts > $wm)] | length' "$obs_file")

        if [ "$FORCE" = false ] && [ "$new_obs_count" -lt "$MIN_OBS" ]; then
            printf 'Only %d new observations since last analysis (%s). Need %d.\n' \
                "$new_obs_count" "$(cut -c1-10 "$watermark_file")" "$MIN_OBS"
            printf 'Keep working, or run with --force to analyze anyway.\n'
            exit 0
        fi

        obs_label="$new_obs_count new observations since $(cut -c1-10 "$watermark_file")"
        # Deduplicate sequences — identical sequences add no new signal
        sequences=$(jq -sc --arg wm "$watermark" '
            map(select(.ts > $wm)) |
            group_by(.sid) |
            map([.[].cat] | join(" → "))[] |
            select(length > 0)
        ' "$obs_file" | sort -u | head -50)
    else
        local total_obs
        total_obs=$(wc -l < "$obs_file")
        if [ "$FORCE" = false ] && [ "$total_obs" -lt "$MIN_OBS" ]; then
            printf 'Not enough observations yet (%d/%d). Keep using Claude Code.\n' \
                "$total_obs" "$MIN_OBS"
            exit 0
        fi
        obs_label="$total_obs observations (first run)"
        sequences=$(jq -sc '
            .[-200:] |
            group_by(.sid) |
            map([.[].cat] | join(" → "))[] |
            select(length > 0)
        ' "$obs_file" | sort -u | head -50)
    fi

    if [ -z "$sequences" ]; then
        echo "No new session sequences to analyze."
        date -u +%Y-%m-%dT%H:%M:%SZ > "$watermark_file"
        exit 0
    fi

    printf 'Analyzing %s...\n' "$obs_label"

    local prompt
    prompt=$(cat <<EOF
Analyze these Claude Code session tool usage sequences and extract behavioral instincts.

DATA: Only tool/category names — no file contents, paths, code, or user data.

Tool sequences (each line = one session, duplicates removed):
${sequences}

Identify up to 5 instincts. Return ONLY a valid JSON array:
[
  {
    "id": "kebab-case-id",
    "trigger": "when X happens",
    "action": "do Y",
    "domain": "workflow|testing|git|debugging|code-style",
    "confidence": 0.60
  }
]

Rules:
- Only patterns clearly supported by the data
- confidence: 0.40 (tentative) to 0.80 (well-supported)
- No invented patterns, no file or path references
- ONLY surface patterns distinctive to this user — skip anything a competent
  developer would do by default (e.g. "uses git", "runs tests", "reads files")
- A valid instinct describes a specific habit that differs from the norm, or a
  consistent ordering/combination of tools that reveals a personal workflow preference
- If no distinctive patterns are found, return an empty array []
EOF
)

    local response
    response=$(echo "$prompt" | claude --no-markdown 2>/dev/null) || {
        echo "Analysis failed. Observations are preserved — try again later."
        exit 1
    }

    local parsed
    parsed=$(echo "$response" | grep -o '\[.*\]' | head -1 | jq -c '.[]' 2>/dev/null) || {
        echo "No instincts found (empty result)."
        date -u +%Y-%m-%dT%H:%M:%SZ > "$watermark_file"
        exit 0
    }

    echo ""
    while IFS= read -r instinct; do
        local id trigger action domain confidence
        id=$(echo "$instinct"         | jq -r '.id // ""')
        trigger=$(echo "$instinct"    | jq -r '.trigger // ""')
        action=$(echo "$instinct"     | jq -r '.action // ""')
        domain=$(echo "$instinct"     | jq -r '.domain // "workflow"')
        confidence=$(echo "$instinct" | jq -r '.confidence // 0.50')
        [ -n "$id" ] && [ -n "$trigger" ] && [ -n "$action" ] && \
            upsert_instinct "$id" "$trigger" "$action" "$domain" "$scope_key" "$confidence"
    done <<< "$parsed"

    # Update watermark — next run will only see observations after this point
    date -u +%Y-%m-%dT%H:%M:%SZ > "$watermark_file"

    echo ""
    echo "Done. Run /instinct-status to review."
}

main "$@"
