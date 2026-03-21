# Enterprise Claude Learning

A privacy-first, enterprise-adapted version of the continuous-learning pattern for Claude Code.

> Based on [continuous-learning-v2](https://github.com/affaan-m/everything-claude-code/blob/main/skills/continuous-learning-v2/SKILL.md) by [@affaan-m](https://github.com/affaan-m).

## What's different from the original

| Concern | Original (v2.1) | This version |
|---|---|---|
| **Observation storage** | Tool inputs, prompts, file paths | Tool names + command category only |
| **Analysis trigger** | Timer every 5 min, separate Haiku API | Session end / threshold, ambient `claude` CLI |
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

Analysis uses the ambient `claude` CLI — the same instance already running in your session, no separate API calls or billing.

## Quick start

### 1. Install

```bash
bash ~/skill-forge/skills/enterprise-learning/install.sh
```

Restart Claude Code for hooks to take effect.

### 2. Work normally

Observations accumulate silently on every tool call.

### 3. Analyze when ready

```bash
/instinct-learn           # Analyze current project
/instinct-learn --global  # Analyze cross-project observations
```

Requires ≥ 20 observations by default.

### 4. Review

```bash
/instinct-status          # Current project + global instincts
/instinct-status --all    # All projects
```

### 5. Share with your team

```bash
/instinct-export -o team-instincts.json
# Send the file via Slack, email, or commit to this repo
```

### 6. Import from teammates

```bash
/instinct-import team-instincts.json --dry-run   # Preview first
/instinct-import team-instincts.json             # Apply
```

## Confidence scoring

| Score | Meaning |
|---|---|
| 0.40–0.50 | Tentative — pattern is emerging |
| 0.60–0.70 | Moderate — reasonably well-supported |
| 0.80–0.90 | Strong — core behavior |

Instincts are **informational** — they inform Claude's suggestions but are not auto-applied without your review.

## File layout

```
~/.claude/enterprise-instincts/
├── hooks-error.log                  # Hook failures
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
| `/instinct-learn` | Analyze observations for current project |
| `/instinct-learn --global` | Analyze cross-project observations |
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
    "max_age_days": 7,       // Purge observations older than this
    "min_to_analyze": 20     // Minimum observations before learn.sh runs
  },
  "learning": {
    "max_confidence": 0.90   // Hard cap on confidence
  },
  "export": {
    "default_min_confidence": 0.50,     // Only export instincts above this
    "include_project_by_default": false // Don't export project instincts by default
  }
}
```

## Uninstall

```bash
bash ~/skill-forge/skills/enterprise-learning/install.sh --uninstall
# Data is preserved. To also delete: rm -rf ~/.claude/enterprise-instincts
```

## Dependencies

- `jq` — JSON parsing
- `claude` CLI — pattern analysis
- `sha256sum` or `shasum` — hashing (both checked automatically)

---

*Designed for enterprise use: local-first, privacy-safe, uses the claude instance you already have.*
