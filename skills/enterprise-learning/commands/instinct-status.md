Run the enterprise learning status script and display the results.

Execute:
```bash
SKILL_DIR=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' ~/.claude/settings.json 2>/dev/null | xargs dirname | xargs dirname)
bash "$SKILL_DIR/scripts/status.sh" $ARGUMENTS
```

If the skill dir cannot be resolved, try: `bash ~/skill-forge/skills/enterprise-learning/scripts/status.sh`

Supported arguments (pass via $ARGUMENTS):
- (no args)   Show project + global instincts
- --global    Show only global instincts
- --all       Show all projects
- --json      Raw JSON output

If there are no instincts yet, remind the user to run /instinct-learn after accumulating 20+ observations.
