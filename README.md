# skill-forge

A shared repository of Claude Code skills, patterns, and configurations.

## Structure

```
skills/          Claude Code skills (slash commands, hooks, scripts)
```

## Skills

| Skill | Description |
|---|---|
| [enterprise-learning](./skills/enterprise-learning/) | Privacy-first continuous learning — observes Claude Code sessions, extracts behavioral instincts, supports team sharing. Enterprise-adapted from [@affaan-m's continuous-learning-v2](https://github.com/affaan-m/everything-claude-code/blob/main/skills/continuous-learning-v2/SKILL.md). |

## Usage

Each skill has its own `install.sh`. Clone this repo and run the installer for any skill you want:

```bash
git clone https://github.com/ijerosimic/skill-forge.git
bash skill-forge/skills/<skill-name>/install.sh
```
