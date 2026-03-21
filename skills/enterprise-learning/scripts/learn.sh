#!/usr/bin/env bash
# scripts/learn.sh — Rule-based instinct learning (no LLM by default)
#
# Usage:
#   learn.sh                  Rule-based analysis of current project
#   learn.sh --global         Analyze global (cross-project) observations
#   learn.sh --llm            Opt-in: also run LLM analysis (uses tokens)
#   learn.sh --min-obs N      Minimum observations before analyzing (default: 20)
#
# Requires: jq

set -uo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTINCT_HOME="${ENTERPRISE_INSTINCT_HOME:-$HOME/.claude/enterprise-instincts}"
MIN_OBS=20
USE_LLM=false
SCOPE="project"

# ── Argument parsing ───────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --llm)       USE_LLM=true ;;
        --global)    SCOPE="global" ;;
        --min-obs)   MIN_OBS="${2:-20}"; shift ;;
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

# Write or update an instinct JSON file.
# Increases confidence if instinct exists; creates it if not.
upsert_instinct() {
    local id="$1" trigger="$2" action="$3" domain="$4" scope="$5"
    local evidence="$6" confidence_delta="$7"

    local instinct_dir
    if [ "$scope" = "global" ]; then
        instinct_dir="$INSTINCT_HOME/instincts/personal"
    else
        instinct_dir="$INSTINCT_HOME/projects/$scope/instincts/personal"
    fi
    mkdir -p "$instinct_dir"

    local file="$instinct_dir/${id}.json"
    local now
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "unknown")

    if [ -f "$file" ]; then
        # Update existing: bump confidence (capped at 0.90), increment evidence
        local updated
        updated=$(jq --arg now "$now" --argjson delta "$confidence_delta" \
            --argjson ev "$evidence" '
            .evidence_count += $ev |
            .confidence = [(.confidence + $delta), 0.90] | min |
            .updated_at = $now
        ' "$file") || return
        echo "$updated" > "$file"
        printf '  updated: %s (confidence: %s)\n' "$id" "$(jq -r '.confidence' "$file")"
    else
        # Create new instinct — only if we have enough evidence
        if [ "$evidence" -lt 5 ]; then
            return
        fi
        local initial_confidence
        initial_confidence=$(echo "$confidence_delta + 0.30" | bc 2>/dev/null || echo "0.40")
        # Cap at 0.70 for brand-new instincts
        initial_confidence=$(echo "if ($initial_confidence > 0.70) 0.70 else $initial_confidence" | bc 2>/dev/null || echo "0.40")
        jq -n \
            --arg id "$id" \
            --arg trigger "$trigger" \
            --arg action "$action" \
            --arg domain "$domain" \
            --arg scope_label "$([ "$scope" = 'global' ] && echo 'global' || echo 'project')" \
            --argjson evidence "$evidence" \
            --argjson confidence "$initial_confidence" \
            --arg now "$now" '
        {
            id: $id,
            trigger: $trigger,
            action: $action,
            domain: $domain,
            scope: $scope_label,
            confidence: $confidence,
            evidence_count: $evidence,
            created_at: $now,
            updated_at: $now
        }' > "$file"
        printf '  created: %s (confidence: %s)\n' "$id" "$initial_confidence"
    fi
}

# ── Rule-based detectors ───────────────────────────────────────────────────────
# All rules operate on sanitized tool/category data — zero content stored.

run_rules() {
    local obs_file="$1" scope="$2"

    local obs_count
    obs_count=$(wc -l < "$obs_file" 2>/dev/null || echo "0")
    if [ "$obs_count" -lt "$MIN_OBS" ]; then
        printf 'Not enough observations yet (%d/%d). Keep using Claude Code.\n' \
            "$obs_count" "$MIN_OBS"
        return
    fi

    printf 'Analyzing %d observations...\n' "$obs_count"

    # Pre-compute session sequences as JSON for reuse
    local sessions
    sessions=$(jq -sc '
        group_by(.sid) |
        map({
            sid: .[0].sid,
            tools: [.[].tool],
            cats: [.[].cat],
            evts: [.[].evt]
        })
    ' "$obs_file") || { echo "Error: failed to parse observations"; return 1; }

    local total_sessions
    total_sessions=$(echo "$sessions" | jq 'length')

    # ── Rule 1: Grep/search before Edit ──────────────────────────────────────
    local grep_then_edit edit_without_grep
    grep_then_edit=$(echo "$sessions" | jq '
        map(select(
            (.tools | index("Grep")) != null and
            (.tools | index("Edit")) != null and
            ((.tools | index("Grep")) < (.tools | index("Edit")))
        )) | length')
    edit_without_grep=$(echo "$sessions" | jq '
        map(select(
            (.tools | index("Edit")) != null and
            ((.tools | index("Grep")) == null or
             (.tools | index("Grep")) > (.tools | index("Edit")))
        )) | length')
    local total_edit_sessions=$(( grep_then_edit + edit_without_grep ))
    if [ "$total_edit_sessions" -ge 5 ]; then
        local ratio
        ratio=$(echo "scale=2; $grep_then_edit / $total_edit_sessions" | bc 2>/dev/null || echo "0")
        if (( $(echo "$ratio > 0.55" | bc -l 2>/dev/null || echo 0) )); then
            local delta
            delta=$(echo "scale=2; $ratio * 0.20" | bc 2>/dev/null || echo "0.10")
            upsert_instinct "grep-before-edit" \
                "before editing a file" \
                "search for the target with Grep first to confirm it exists and find the exact location" \
                "workflow" "$scope" "$grep_then_edit" "$delta"
        fi
    fi

    # ── Rule 2: Read before Edit ──────────────────────────────────────────────
    local read_then_edit edit_unread
    read_then_edit=$(echo "$sessions" | jq '
        map(select(
            (.tools | index("Read")) != null and
            (.tools | index("Edit")) != null and
            ((.tools | index("Read")) < (.tools | index("Edit")))
        )) | length')
    edit_unread=$(echo "$sessions" | jq '
        map(select(
            (.tools | index("Edit")) != null and
            ((.tools | index("Read")) == null or
             (.tools | index("Read")) > (.tools | index("Edit")))
        )) | length')
    local total_e=$(( read_then_edit + edit_unread ))
    if [ "$total_e" -ge 5 ]; then
        local r
        r=$(echo "scale=2; $read_then_edit / $total_e" | bc 2>/dev/null || echo "0")
        if (( $(echo "$r > 0.60" | bc -l 2>/dev/null || echo 0) )); then
            local d
            d=$(echo "scale=2; $r * 0.20" | bc 2>/dev/null || echo "0.10")
            upsert_instinct "read-before-edit" \
                "before editing a file" \
                "read the file first to understand context before making changes" \
                "workflow" "$scope" "$read_then_edit" "$d"
        fi
    fi

    # ── Rule 3: Tests after code changes ─────────────────────────────────────
    local test_after_edit edit_no_test
    test_after_edit=$(echo "$sessions" | jq '
        map(select(
            ((.tools | index("Edit")) != null or (.tools | index("Write")) != null) and
            (.cats | index("test")) != null
        )) | length')
    edit_no_test=$(echo "$sessions" | jq '
        map(select(
            ((.tools | index("Edit")) != null or (.tools | index("Write")) != null) and
            (.cats | index("test")) == null
        )) | length')
    local total_code=$(( test_after_edit + edit_no_test ))
    if [ "$total_code" -ge 5 ]; then
        local tr
        tr=$(echo "scale=2; $test_after_edit / $total_code" | bc 2>/dev/null || echo "0")
        if (( $(echo "$tr > 0.45" | bc -l 2>/dev/null || echo 0) )); then
            local td
            td=$(echo "scale=2; $tr * 0.18" | bc 2>/dev/null || echo "0.08")
            upsert_instinct "test-after-code-change" \
                "after editing or writing code" \
                "run the relevant test suite to verify the change" \
                "testing" "$scope" "$test_after_edit" "$td"
        fi
    fi

    # ── Rule 4: Git commit discipline ────────────────────────────────────────
    local sessions_with_git sessions_with_commit
    sessions_with_git=$(echo "$sessions" | jq 'map(select(.cats | index("git") != null)) | length')
    sessions_with_commit=$(echo "$sessions" | jq '
        map(select(
            .cats | index("git") != null
        )) | length')
    if [ "$sessions_with_git" -ge 5 ]; then
        upsert_instinct "uses-git-regularly" \
            "completing a unit of work" \
            "commit changes to git with a descriptive message" \
            "git" "$scope" "$sessions_with_git" "0.05"
    fi

    # ── Rule 5: Parallel searches (multiple Grep before Edit) ─────────────────
    local parallel_grep
    parallel_grep=$(echo "$sessions" | jq '
        map(select(
            ([.tools[] | select(. == "Grep")] | length) >= 2 and
            (.tools | index("Edit")) != null
        )) | length')
    if [ "$parallel_grep" -ge 5 ]; then
        upsert_instinct "multi-search-before-edit" \
            "when unsure of a symbol or pattern location" \
            "run multiple Grep searches to confirm before editing" \
            "workflow" "$scope" "$parallel_grep" "0.08"
    fi

    # ── Rule 6: Web search before code changes ────────────────────────────────
    local web_then_code
    web_then_code=$(echo "$sessions" | jq '
        map(select(
            (.tools | index("WebSearch")) != null and
            ((.tools | index("Edit")) != null or (.tools | index("Write")) != null) and
            ((.tools | index("WebSearch")) < (
                [(.tools | index("Edit")), (.tools | index("Write"))] | map(select(. != null)) | min
            ))
        )) | length')
    if [ "$web_then_code" -ge 4 ]; then
        upsert_instinct "research-before-implementing" \
            "before implementing something unfamiliar" \
            "search for documentation or examples before writing code" \
            "workflow" "$scope" "$web_then_code" "0.08"
    fi

    printf 'Rule-based analysis complete.\n'
}

# ── LLM-assisted analysis (opt-in) ────────────────────────────────────────────
run_llm_analysis() {
    local obs_file="$1" scope="$2"

    command -v claude &>/dev/null || {
        echo "Error: 'claude' CLI not found. Cannot run LLM analysis."
        return 1
    }

    echo "Building sanitized prompt (no file contents or paths)..."

    # Extract recent tool sequences — sanitized, no content
    local sequences
    sequences=$(jq -sc '
        .[-200:] |  # Last 200 observations only
        group_by(.sid) |
        map([.[].cat] | join(" → "))[] |
        select(length > 0)
    ' "$obs_file" | head -50)

    local prompt
    prompt=$(cat <<EOF
You are analyzing Claude Code session tool usage patterns to extract behavioral instincts.

IMPORTANT: The data below contains ONLY tool/category names — no file contents, paths, code, or user data.

Tool sequences from recent sessions (each line = one session):
${sequences}

Identify 3-5 distinct behavioral patterns worth learning. Return ONLY valid JSON array:
[
  {
    "id": "kebab-case-id",
    "trigger": "when X happens",
    "action": "do Y",
    "domain": "workflow|testing|git|debugging|code-style",
    "confidence_delta": 0.10
  }
]

Rules: Only patterns clearly supported by the data. No invented patterns. No file/path references.
EOF
)

    echo "Calling Claude for pattern analysis..."
    local response
    response=$(echo "$prompt" | claude --no-markdown 2>/dev/null) || {
        echo "LLM analysis failed. Rule-based results still saved."
        return 1
    }

    # Parse and create instincts from LLM response
    local parsed
    parsed=$(echo "$response" | grep -o '\[.*\]' | head -1 | jq -c '.[]' 2>/dev/null) || {
        echo "Could not parse LLM response as JSON. Skipping."
        return 0
    }

    echo "Processing LLM suggestions..."
    while IFS= read -r instinct; do
        local id trigger action domain delta
        id=$(echo "$instinct" | jq -r '.id // ""')
        trigger=$(echo "$instinct" | jq -r '.trigger // ""')
        action=$(echo "$instinct" | jq -r '.action // ""')
        domain=$(echo "$instinct" | jq -r '.domain // "workflow"')
        delta=$(echo "$instinct" | jq -r '.confidence_delta // 0.08')
        [ -n "$id" ] && [ -n "$trigger" ] && [ -n "$action" ] && \
            upsert_instinct "$id" "$trigger" "$action" "$domain" "$scope" 5 "$delta"
    done <<< "$parsed"
}

# ── Entry point ────────────────────────────────────────────────────────────────
main() {
    command -v jq &>/dev/null || { echo "Error: jq is required."; exit 1; }
    command -v bc &>/dev/null || { echo "Error: bc is required."; exit 1; }

    local project_hash obs_file scope_key

    if [ "$SCOPE" = "global" ]; then
        obs_file="$INSTINCT_HOME/observations/obs.jsonl"
        scope_key="global"
        printf 'Scope: global\n'
    else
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

    [ -f "$obs_file" ] || { echo "No observations found at $obs_file"; exit 0; }

    echo ""
    printf '=== Rule-based analysis ===\n'
    run_rules "$obs_file" "$scope_key"

    if [ "$USE_LLM" = true ]; then
        echo ""
        printf '=== LLM-assisted analysis (opt-in) ===\n'
        printf 'Note: Only sanitized tool sequences sent — no file contents or paths.\n'
        run_llm_analysis "$obs_file" "$scope_key"
    fi

    echo ""
    echo "Done. Run /instinct-status to review."
}

main "$@"
