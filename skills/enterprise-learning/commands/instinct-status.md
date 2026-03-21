Run the enterprise learning status script and display the results.

Execute the following command and format the output for the user:

```bash
bash ~/.claude/enterprise-instincts/../  # resolve skill dir from settings
```

Actually, run:
```bash
SKILL_DIR=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' ~/.claude/settings.json 2>/dev/null | xargs dirname | xargs dirname)
bash "$SKILL_DIR/scripts/status.sh" $ARGUMENTS
```

If the skill dir cannot be resolved, try: `bash ~/enterprise-claude-learning/scripts/status.sh`

Display the output as-is. Group instincts visually by domain. If there are no instincts yet, remind the user to run /instinct-learn after accumulating 20+ observations.

Pass any arguments from $ARGUMENTS (e.g. --global, --all, --json).
