Run the enterprise learning analysis to extract behavioral patterns from observations.

Execute:
```bash
SKILL_DIR=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' ~/.claude/settings.json 2>/dev/null | xargs dirname | xargs dirname)
bash "$SKILL_DIR/scripts/learn.sh" $ARGUMENTS
```

If the skill dir cannot be resolved, try: `bash ~/skill-forge/skills/enterprise-learning/scripts/learn.sh`

Supported arguments (pass via $ARGUMENTS):
- (no args)       Analyze current project observations
- --global        Analyze global cross-project observations
- --min-obs N     Require at least N observations before analyzing (default: 20)

After running, show the user a summary of what was learned and suggest running /instinct-status to review.
