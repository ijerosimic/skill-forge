Import team instincts from an export file.

Execute:
```bash
SKILL_DIR=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' ~/.claude/settings.json 2>/dev/null | xargs dirname | xargs dirname)
bash "$SKILL_DIR/scripts/import.sh" $ARGUMENTS
```

If the skill dir cannot be resolved, try: `bash ~/enterprise-claude-learning/scripts/import.sh`

Usage: /instinct-import <file.json> [options]

Supported arguments (pass via $ARGUMENTS):
- <file.json>    Path to the instincts export file (required)
- --project      Import into current project's store instead of global
- --dry-run      Preview what would be imported without writing anything
- --force        Overwrite local instincts even if they have higher confidence

MERGE BEHAVIOR:
- If local confidence >= import confidence: skip (local knowledge wins)
- If local confidence < import confidence: merge (weighted average)
- New instincts: imported at their original confidence score
- Always run --dry-run first to preview the changes

After importing, suggest running /instinct-status to review the merged instincts.
