Export learned instincts for team sharing.

Execute:
```bash
SKILL_DIR=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' ~/.claude/settings.json 2>/dev/null | xargs dirname | xargs dirname)
bash "$SKILL_DIR/scripts/export.sh" $ARGUMENTS
```

If the skill dir cannot be resolved, try: `bash ~/enterprise-claude-learning/scripts/export.sh`

Supported arguments (pass via $ARGUMENTS):
- -o <file>              Write to file instead of stdout
- --include-project      Also include current project instincts (user's responsibility)
- --domain <domain>      Filter by domain (workflow, testing, git, debugging, code-style)
- --min-confidence 0.60  Only export instincts above this confidence threshold

PRIVACY NOTE: By default, only global instincts are exported. Raw observations are NEVER
exported — only the derived patterns. The exporter's identity is hashed, not exposed.

If no output file is specified, display the JSON to the user and suggest saving it with -o.
Remind the user that this file is safe to share with the team via Slack, email, or a shared repo.
