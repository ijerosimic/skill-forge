# Enterprise Claude Learning

A privacy-first, enterprise-adapted version of the continuous-learning pattern for Claude Code.

> Based on [continuous-learning-v2](https://github.com/affaan-m/everything-claude-code/blob/main/skills/continuous-learning-v2/SKILL.md) by [@affaan-m](https://github.com/affaan-m).

## What's different from the original

| Concern | Original (v2.1) | This version |
|---|---|---|
| **Observation storage** | Tool inputs, prompts, file paths | Tool names + command category only |
| **Background LLM observer** | Runs every 5 min automatically | Off by default; `--llm` flag is opt-in |
| **Token cost** | Ongoing background Haiku calls | Zero LLM calls unless you ask |
| **Data on disk** | Plaintext paths, args, content | No file contents, paths, or prompts |
| **Session IDs** | Raw UUIDs | SHA-256 hashed (linkable, not traceable) |
| **Hook failures** | Silent | Logged to `hooks-error.log` |
| **Observation retention** | Unbounded | Auto-purged after 7 days (configurable) |
| **Team sharing** | Export/import (original) | Export/import with confidence merging |
| **Instinct application** | Auto at confidence ≥ 0.7 | Informational only — you decide |

## Privacy guarantee

The `observe.sh` hook records **only**:

```
tool_name   | "Edit", "Grep", "Bash", etc.
category    | For Bash: "git", "test", "build", etc. (first token only)
event_type  | "pre" or "post"
outcome     | "success", "error", or null
session_id  | SHA-256 hash of the raw session ID (8 chars)
project     | SHA-256 hash of git remote URL (12 chars)
timestamp   | UTC ISO-8601
```

It **never** records: file paths, file contents, search patterns, command arguments, prompts, or any user data.

## Quick start

### 1. Install

```bash
bash ~/enterprise-claude-learning/install.sh
```

Restart Claude Code for hooks to take effect.

### 2. Work normally

Patterns accumulate automatically in the background with zero LLM cost.

### 3. Analyze when ready

```bash
/instinct-learn          # Rule-based analysis (free)
/instinct-learn --llm    # Also LLM-assisted (uses tokens, opt-in)
```

Requires ≥ 20 observations by default.

### 4. Review

```bash
/instinct-status         # Current project + global instincts
/instinct-status --all   # All projects
```

### 5. Share with your team

```bash
/instinct-export -o team-instincts.json
# Send the file via Slack, email, or commit to a shared repo
```

### 6. Import from teammates

```bash
/instinct-import team-instincts.json --dry-run   # Preview first
/instinct-import team-instincts.json             # Apply
```

## Detected patterns (rule-based, zero cost)

| Pattern | What it detects |
|---|---|
| `grep-before-edit` | You usually search before editing |
| `read-before-edit` | You usually read a file before editing it |
| `test-after-code-change` | You run tests after editing/writing code |
| `uses-git-regularly` | You commit frequently |
| `multi-search-before-edit` | You run multiple Greps before editing |
| `research-before-implementing` | You WebSearch before writing new code |

## Confidence scoring

| Score | Meaning |
|---|---|
| 0.3–0.4 | Tentative — not enough evidence |
| 0.5–0.6 | Moderate — pattern is emerging |
| 0.7–0.8 | Strong — well-supported |
| 0.9 | Maximum — core behavior |

New instincts start at max 0.70. Confidence grows with evidence. Minimum 5 supporting observations before an instinct is created.

Unlike the original, instincts here are **informational** — they inform Claude's suggestions but are not auto-applied without your review.

## File layout

```
~/.claude/enterprise-instincts/
├── hooks-error.log                  # Hook failures (check if instincts aren't growing)
├── observations/obs.jsonl           # Global observations (no project detected)
├── instincts/
│   ├── personal/                    # Your auto-learned global instincts
│   └── inherited/                   # Instincts imported from teammates
└── projects/
    └── <12-char-hash>/
        ├── project.json             # Project name + metadata
        ├── observations/obs.jsonl   # Project-scoped observations
        └── instincts/
            ├── personal/            # Project-specific auto-learned
            └── inherited/           # Project-specific imported
```

## Commands

| Command | Purpose |
|---|---|
| `/instinct-learn` | Extract patterns from observations (rule-based, free) |
| `/instinct-learn --llm` | Also run LLM analysis (opt-in, uses tokens) |
| `/instinct-status` | View instincts for current project + global |
| `/instinct-status --all` | View all projects |
| `/instinct-export -o file.json` | Export for team sharing |
| `/instinct-import file.json` | Import team instincts |
| `/instinct-import file.json --dry-run` | Preview import |

## Configuration

Edit `config.json` in the skill directory:

```json
{
  "observations": {
    "max_age_days": 7,        // Purge observations older than this
    "min_to_analyze": 20      // Minimum obs before learn.sh runs
  },
  "learning": {
    "llm_enabled_by_default": false,   // Never run LLM without --llm flag
    "min_evidence_to_create": 5,       // Min supporting sessions for new instinct
    "max_confidence": 0.90             // Hard cap on confidence
  },
  "export": {
    "default_min_confidence": 0.50,    // Only export instincts above this
    "include_project_by_default": false // Don't export project instincts by default
  }
}
```

## Uninstall

```bash
bash ~/enterprise-claude-learning/install.sh --uninstall
# Data is preserved. To also delete: rm -rf ~/.claude/enterprise-instincts
```

## Dependencies

- `jq` — JSON parsing
- `bc` — floating point arithmetic for confidence scoring
- `sha256sum` or `shasum` — hashing (both checked automatically)

---

*Designed for enterprise use: local-first, privacy-safe, zero background cost.*
