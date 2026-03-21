# skill-forge

A shared repository of Claude Code skills, patterns, and configurations for enterprise use.

## Structure

```
skills/    Claude Code skills (slash commands, hooks, scripts)
```

## Skills

| Skill | Description |
|---|---|
| [enterprise-learning](./skills/enterprise-learning/) | Continuously learns your workflow habits from Claude Code sessions and surfaces them as instincts. Privacy-safe (no file contents or paths stored), team-shareable via export/import. Adapted from [@affaan-m's continuous-learning-v2](https://github.com/affaan-m/everything-claude-code/blob/main/skills/continuous-learning-v2/SKILL.md). |

## Installing a skill

Each skill has its own `install.sh` which registers hooks, copies slash commands, and creates data directories.

```bash
git clone https://github.com/ijerosimic/skill-forge.git
bash skill-forge/skills/<skill-name>/install.sh
```

Restart Claude Code after installing for hooks to take effect.

## Contributing

Add new skills under `skills/<skill-name>/` with at minimum:

```
skills/<skill-name>/
├── SKILL.md       # What it does, how to use it
├── install.sh     # Setup script
└── ...
```
