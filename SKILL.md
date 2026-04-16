---
name: release
description: >
  Ship a release on GitHub Actions while keeping the repo private outside the
  build window. Picks the version from recent commits, drafts release notes,
  flips the repo public via gh, runs the project's bump script (full or
  per-module), watches CI, reacts to failures, and always re-privatises the
  repo when done. Repo is auto-detected from the current git remote.
  Use when user says "release", "ship", "cut a release", "bump and publish",
  "release public", or invokes /release. Project must have
  `./scripts/bump_version.sh` and/or `./scripts/bump_module.sh`.
---

# Release skill

Orchestrates a release on GitHub Actions while burning **public-tier free
Actions minutes**, then locks the repo back to private. Repo only stays public
for the duration of the build.

## Project detection (run first, every time)

Before doing anything else, detect the project context:

1. `REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner)` — fails if
   not in a git repo with a GitHub remote → abort with a clear message.
2. Check the bump scripts the user is asking about exist:
   - `./scripts/bump_version.sh` for full releases
   - `./scripts/bump_module.sh` for module hotfixes
   If the relevant one is missing, abort and tell the user this skill expects
   that script (don't try to invent the bump logic).
3. `PROJECT_ROOT=$(git rev-parse --show-toplevel)` and run all subsequent
   commands from there.
4. Use `$REPO` everywhere the wrapper or `gh` commands need owner/repo. Never
   hardcode a repo name.

If the user invokes `/release` from a project that doesn't match these
preconditions, stop and explain — do not improvise a release flow.

The `with_public_ci.sh` helper handles the irreducibly mechanical part —
flipping visibility with a `trap` that ALWAYS restores private on exit. You
handle the judgment: which version, which scope, what to put in the notes,
and how to react if CI fails.

## Invocation

- `/release` — analyse, propose, await OK, then ship
- `/release full <version>` — full app + all modules (e.g. `1.0.27`)
- `/release module <name> <version>` — single module hotfix (e.g. `color_checker 1.0.26.1`)
- `/release auto` — fully autonomous: analyse, decide, ship, react to failures, restore

Assume `gh` is authenticated and the user has push rights to `$REPO`.

## Phase 1 — Analyse

1. `git fetch --tags origin` to be current.
2. Last release tag: `git describe --tags --abbrev=0 --match 'v*'`.
3. Diff scope: `git log --oneline LAST..HEAD` and `git diff --stat LAST..HEAD`.
4. Classify each touched path to decide scope:
   - If the project has a `CLAUDE.md` with explicit "full release vs module
     hotfix" rules (look for those keywords), follow them.
   - Otherwise infer: changes outside any `bump_module.sh`-target package →
     full release; changes only inside one such package → module hotfix; both →
     full release.
   - When in doubt, ask the user.
5. Suggest version bump:
   - patch if all commits are `fix:` / `chore:` / `docs:`
   - minor if any `feat:` exists
   - major only if user explicitly requests
   - module hotfix → 4-segment within current base (e.g. `1.0.26.1` after `1.0.26`)

## Phase 2 — Propose

Show the user, in one screen:
- Scope (full vs module)
- Suggested version
- Commit list grouped by type (feat / fix / chore)
- Draft release notes (markdown, ≤ 12 bullets, present tense, user-facing language)
- Estimated CI duration (full ≈ 12 min, single module ≈ 4 min)

Wait for user confirmation. Accept "go", "ship it", or any explicit version override.

## Phase 3 — Pre-flight

Block if any of these are true; report them and stop:
- `git diff --cached --name-only` non-empty (staged changes pending)
- `.venv/bin/ruff check src/ tests/ --exclude=tests/ai_lab --quiet` fails
- Tag already exists locally or remote (`git tag -l vX.Y.Z`, `git ls-remote --tags origin vX.Y.Z`)
- `git log -p LAST..HEAD | grep -iE 'password|api[_-]?key|secret.*=.*[a-z0-9]{16}'`
  finds anything (one-off lint — false positives possible, surface them)

Also confirm with the user that no plaintext credentials exist in tree before
the public window opens. This is a one-line ack, not a re-audit.

## Phase 4 — Ship

Run via the wrapper. The wrapper records original visibility, flips public,
runs the bump command (which pushes commit + tag), and restores private on
exit no matter what.

For a full release:
```
~/.claude/skills/release/with_public_ci.sh \
    "$REPO" \
    ./scripts/bump_version.sh <version>
```

For a module hotfix:
```
~/.claude/skills/release/with_public_ci.sh \
    "$REPO" \
    ./scripts/bump_module.sh <module> <version>
```

The bump scripts push the tag synchronously. The wrapper does NOT poll CI —
that's the next phase. **Important**: the wrapper restores private as soon as
it exits, so do NOT exit the wrapper before CI is done. Either:
- wait for CI inside the wrapped command, or
- (preferred) re-flip public via a second wrapper call for the watch phase

Simpler pattern: do bump + watch inside the same wrapper invocation, by passing
a small inline shell that does both:

```
~/.claude/skills/release/with_public_ci.sh \
    "$REPO" \
    bash -c './scripts/bump_version.sh <version> && \
             sleep 8 && \
             gh run watch --exit-status $(gh run list --limit 1 --json databaseId -q .[0].databaseId)'
```

For a full release multiple workflows fire (release, build-modules, docker).
Tag-triggered runs are NOT on `main` — their `headBranch` is the tag name
(e.g. `v1.0.27`). Filtering by `--branch main` will silently skip them and
the wrapper will exit while the installer build is still running on the
now-private repo.

Correct watch filter — match BOTH the bumped main commit AND the tag ref:

```bash
gh run list --limit 30 --json status,conclusion,headBranch,createdAt \
  -q "[.[]
       | select(.createdAt >= \"$BUMP_TS\")
       | select(.headBranch == \"main\" or .headBranch == \"v$VERSION\")
      ]"
```

Poll that until every entry has `status == \"completed\"`. Then check
`conclusion`. Don't trust the first "all done" reading — wait until the
total run count stabilises (tag-push runs sometimes register 10-20s after
the initial branch-push runs).

## Phase 5 — React to CI failure

When `gh run watch --exit-status` returns non-zero:

1. Identify failing job: `gh run view <run-id> --json jobs -q '.jobs[] | select(.conclusion=="failure") | .name'`.
2. Pull failing logs: `gh run view <run-id> --log-failed`.
3. Classify:
   - **Build failure** (compile error, missing import, Cython error) → diagnose,
     propose patch, ask user for go-ahead to commit + retry
   - **Flaky / infra** (network timeout, runner died) → suggest re-run via
     `gh run rerun <run-id>`
   - **Test failure** → show failing test, suggest local repro
4. While diagnosing, the wrapper has already exited and the repo is private
   again. That is correct — once code needs editing, no reason to stay public.
5. After fix is committed, re-trigger by either:
   - bumping the patch level (preferred for module: `X.Y.Z.P+1`)
   - or, if same tag must rerun, delete + re-push (rare)

## Phase 6 — Post-release

After all CI is green:
- Print release URL: `gh release view vX.Y.Z --web` link (don't open)
- For module hotfixes, print the VPS import curl (already produced by
  bump_module.sh — reuse its tail output)
- For full releases, print: `docker compose pull && docker compose down &&
  docker compose up -d` for the VPS

Confirm visibility is back to its original state:
`gh repo view "$REPO" --json visibility`

## Notes

- Never skip the wrapper, even for "quick" hotfixes. The trap is the only
  guarantee against accidentally leaving the repo public.
- Do not re-implement what `bump_version.sh` / `bump_module.sh` already do
  (ruff, version sed, commit, push, tag). Always shell out to them.
- Release notes draft → save in conversation, not as a file. Only write to
  the GitHub Release body via `gh release edit vX.Y.Z --notes-file -` if user
  approves the text.
- If the user says "just bump, I'll watch CI myself", run the wrapper with
  only the bump command and stop. Do not auto-watch.
- The `with_public_ci.sh` wrapper restores the *original* visibility, not
  hardcoded "private" — safe to run on already-public repos (no-op flip).
