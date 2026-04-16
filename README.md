# claude-skill-release

A [Claude Code](https://claude.ai/code) skill that orchestrates GitHub releases for private repos using free public-tier Actions minutes.

## What it does

1. **Analyses** commits since the last tag and proposes a version bump (patch/minor/major)
2. **Flips** the repo to public so GitHub Actions run on free tier
3. **Bumps** the version via your project's bump script, pushes commit + tag
4. **Watches** all CI workflows until they complete
5. **Restores** the repo to private (guaranteed by a shell trap, even on Ctrl-C or failure)
6. **Reacts** to CI failures: diagnoses, suggests fixes, offers re-runs

## Requirements

- [`gh`](https://cli.github.com/) authenticated with repo admin rights
- Your project must have one or both of:
  - `./scripts/bump_version.sh <version>` for full releases
  - `./scripts/bump_module.sh <module> <version>` for module hotfixes
- These scripts handle version string replacement, commit, push, and tagging

## Installation

Copy the skill into your Claude Code skills directory:

```bash
mkdir -p ~/.claude/skills/release
cp SKILL.md with_public_ci.sh ~/.claude/skills/release/
chmod +x ~/.claude/skills/release/with_public_ci.sh
```

Then register it in your Claude Code settings (`~/.claude/settings.json` or project-level):

```json
{
  "skills": ["~/.claude/skills/release"]
}
```

## Usage

In any Claude Code conversation inside a git repo with the bump scripts:

```
/release              # analyse, propose, confirm, ship
/release full 1.2.0   # full release at specific version
/release module ai 1.2.0.1   # single module hotfix
/release auto         # fully autonomous (no confirmation prompts)
```

## How it works

### The visibility wrapper (`with_public_ci.sh`)

The core safety mechanism. It:

1. Records the repo's current visibility
2. Flips it to public
3. Runs whatever command you pass
4. **Always** restores the original visibility on exit (via `trap EXIT INT TERM`)

```bash
# Standalone usage (the skill calls this automatically):
./with_public_ci.sh owner/repo ./scripts/bump_version.sh 1.2.0
```

The wrapper is deliberately minimal and single-purpose. It never polls CI, never makes version decisions, never touches code. Its only job: don't leave the repo public by accident.

### Scope detection

The skill reads your project's `CLAUDE.md` for explicit rules on what constitutes a full release vs. a module hotfix. If no rules are found, it infers:

- Changes outside module packages -> full release
- Changes only inside one module package -> module hotfix
- Changes in both -> full release

### CI watching

For full releases, multiple workflows fire on different refs (the main branch push and the tag push). The skill tracks all runs created after the bump timestamp, waiting for every one to complete before exiting the public window.

## Files

| File | Purpose |
|------|---------|
| `SKILL.md` | Skill definition (instructions for Claude Code) |
| `with_public_ci.sh` | Visibility wrapper with guaranteed restore |

## License

MIT
