# hivesmith

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

A dev-workflow bundle for Claude Code, Codex, Gemini, Copilot, Factory, and Pi. Gives compatible agents a shared harness — a structured `docs/` system of record, a feature pipeline that drives PRs to convergence, and recurring background workflows that keep the codebase legible — installable into any project in one command.

Extracted from the [claude-mux](https://github.com/lucascaro/claude-mux) development process. Layout and loop primitives follow the pattern documented in OpenAI's [*Harness engineering*](https://openai.com/index/harness-engineering/) post.

## Why

Most AI coding agents have no persistent memory of what's being worked on and no coordination with each other. Hivesmith gives them a shared structure:

- **A repo-as-system-of-record layout** — product specs (the *what/why*) in `docs/product-specs/`, exec plans (the *how*, with append-only Decision log + Progress) in `docs/exec-plans/{active,completed}/`, plus stubs for `DESIGN.md`, `RELIABILITY.md`, `SECURITY.md`, `QUALITY_SCORE.md`, `golden-principles.md`. `AGENTS.md` is a short table of contents that points into the tree.
- **A feature pipeline** — ingest a GitHub issue, triage it, research the codebase, plan, implement, and ship. Each step is a single skill writing to `docs/`. Any supported harness — including Pi — can pick up where another left off.
- **PR convergence** — `/review-loop` drives any PR through review → autofix → re-review until findings clear or escalation criteria hit. `feature-implement` calls it after opening the PR; you can also run it on hand-authored PRs.
- **Recurring sweeps** — `/doc-garden` watches `docs/` for staleness and opens scoped fix-up PRs; `/gc-sweep` reads `golden-principles.md`, finds deviations in the codebase, and opens small refactor PRs; `/code-garden` runs a daily one-category code-hygiene sweep and opens at most one small PR per run.
- **A cross-project second brain** — `~/.hivesmith/brain/` is a git-tracked, scope-tagged store of durable lessons (gotchas, conventions, decisions) that hivesmith skills accumulate across every project. Read at the start of `feature-new` / `feature-triage` / `feature-research` / `feature-plan` / `feature-implement` / `review-pr`; appended at convergence by `feature-implement` / `review-pr` / `review-loop`. Each read is best-effort and skipped when the same entries are already in context from an earlier step in the run. Promotion across projects is gated by `/brain-promote`; tidying happens via `/brain-garden`.
- **A coordinator for parallel features** — `/coordinator` dispatches one worker per feature, and each runs `/feature-loop --park` in its own worktree. Workers never wait on a prompt: at every approval stop they commit the pending decision to their branch and end. The coordinator batches those decisions for you, and dispatches each worker again with your answer. State lives on the feature branches and in `gh`, reconciled by a tested script, so the coordinator survives compaction and restarts. Concurrency is capped, and two plans that touch the same files never run together.
- **An inbound PR queue** — `/pr-queue` is the maintainer-side counterpart to the feature pipeline. It orders the open PRs by dependency and readiness, triages each one read-only (premise first: is the bug real and can it even occur here), explains it in terms of what a user would notice, and gates every action on your decision. A fork or a protected branch is reviewed read-only; only a branch you can push to may go through `/review-loop`.
- **A size-adaptive PR review** — `/review-pr` reviews the diff against four dimensions (correctness, safety, security, performance/UX/consistency) and then investigates what the diff reaches outside itself. It runs as one linear pass on an ordinary PR and uses parallel agents on a large one when the host provides them; otherwise it runs inline and reports that fan-out was unavailable.
- **A release workflow** — changelog, version bump, and release script scaffolded once and invocable from any supported agent.

## What you get

### Skills

The table below uses bare slash commands for hosts that support them (such as Claude Code). In Pi, invoke the installed skill as `/skill:<installed-name>`.

**Feature pipeline**

| Skill | What it does |
|---|---|
| `/brainstorm [idea]` | Turn a vague idea into a spec worth planning against — interrogates the problem (not the implementation), drafts Problem / Desired behavior / Success criteria / Non-goals, then hands off to `/feature-new`. Pre-pipeline; `/feature-loop` points here when a description names no concrete observable change |
| `/feature-next` | Show pipeline status and recommend the next action |
| `/feature-ingest <#>` | Ingest a GitHub issue into `docs/product-specs/` |
| `/feature-triage [#]` | Classify type, complexity, and priority |
| `/feature-research [#]` | Explore the codebase, create the exec plan |
| `/feature-plan [# \| slug \| "description"]` | Turn an issue — or an ambiguous one-line prompt — into an executable plan. Interrogates you until the design is settled, then writes the exec plan (issue mode) or `~/.hivesmith/plans/<slug>.md` (free-form mode) |
| `/feature-plan-review [# \| slug]` | Verify a plan against the code it claims to touch, find the gaps, strip the YAGNI, resolve the open questions. Edits the plan in place |
| `/feature-plan-handoff [# \| slug]` | Gate a plan for readiness and print copy-pasteable pickup instructions for a fresh agent in any harness or worktree |
| `/feature-implement [#]` | Code, test, commit, open a PR, drive convergence via `/review-loop` |
| `/feature-new [description]` | Create a GitHub issue then run ingest + triage |
| `/coordinator [# ... \| description]` | Run this session as the coordinator over several features at once. It reconciles in-flight work from git and gh, puts every decision waiting on you first, and dispatches one parked-mode `/feature-loop` worker per feature into its own worktree. It never merges, releases or deletes on its own. `hs-coordinator hook install` (Claude Code only) measures any file edit the coordinator makes |
| `/feature-loop [# \| description]` | Drive one feature autonomously to a merge-ready PR — clarifying questions, then one plan approval and one merge stop (an accepted decision record can stand in for either) |
| `/plan-html <task>` | Render a plan as self-contained HTML with per-section feedback textareas + ✓ Approve button, backed by a localhost feedback server. Used by `feature-loop` at its plan stop by default; set `HIVESMITH_PLAN_HTML=0` to opt out. |

**Loop primitives**

| Skill | What it does |
|---|---|
| `/review-loop [#]` | Drive a PR through review → autofix → re-review until findings clear or escalation criteria hit |
| `/doc-garden` | Recurring sweep over `docs/` — detect stale docs, broken cross-links, drifted generated content; open one scoped fix-up PR per doc |
| `/gc-sweep` | Read `golden-principles.md`, scan the codebase for deviations, open small targeted refactor PRs (one principle per PR) |
| `/code-garden` | Daily incremental code-hygiene sweep — rotate one category (stale refs, deprecated usage, dead code, lint drift, dep patches, TODO triage, test gaps, flaky tests), fix one bounded thing, open at most one small PR; ledger in `.hivesmith/garden-ledger.md` |
| `/brain-ask <question>` | Search the brain and answer with citations |
| `/brain-garden` | Tend `~/.hivesmith/brain/`: regenerate the index, archive expired entries, surface promotion + dedupe candidates |
| `/branch-sweep [--offline]` | Clean up finished worktrees, local and remote branches and stale tracking refs in the current repo, even after squash merges. Sorts everything into safe / ambiguous / keep, removes the safe set on one confirmation, asks per item for anything that would lose work, and never touches stash |
| `/brain-promote [<slug>]` | Broaden a brain entry's scope (project → user / ecosystem / universal). The only path that broadens scope. With no slug, presents a picker. |

**Review and release**

| Skill | What it does |
|---|---|
| `/pr-queue` | Triage, explain, approve and land a queue of inbound PRs — premise check first, one decision per PR |
| `/review-pr <#>` | Deep PR review — linear two-pass, fans out only on large diffs (used by `/review-loop`) |
| `/autofix [#]` | Apply safe fixes from review findings, CI failures, or PR comments (used by `/review-loop`) |
| `/changelog-update` | Add an `[Unreleased]` entry to `CHANGELOG.md` |
| `/release <version>` | Pre-flight checks, version-bump suggestion, runs `scripts/release.sh` |

**Setup**

| Skill | What it does |
|---|---|
| `/hivesmith-init` | Scaffold the harness layout into a project (see below). `--migrate` splits an existing `features/` layout into `docs/`. |
| `/namecheck` | Check name availability on npm, GitHub, and popular TLDs |

### Templates

One-time scaffolding copied into your project by `/hivesmith-init`:

- `docs/product-specs/`, `docs/exec-plans/{active,completed}/`, `docs/design-docs/`, `docs/decisions/`, `docs/references/`, `docs/generated/` — the system-of-record tree
- `docs/product-specs/_template.md`, `docs/exec-plans/_template.md` — file shapes the pipeline writes to
- `docs/exec-plans/tech-debt-tracker.md`, `docs/design-docs/core-beliefs.md`, `docs/decisions/README.md` + `_template.md`
- `AGENTS.md` table of contents — or `AGENTS.hivesmith.md` appended to an existing `AGENTS.md`
- `DESIGN.md`, `RELIABILITY.md`, `SECURITY.md`, `QUALITY_SCORE.md`, `PRODUCT_SENSE.md`, `PLANS.md`, `FRONTEND.md` — top-level stubs
- `golden-principles.md` — mechanical rules `/gc-sweep` enforces
- `CHANGELOG.md` (Keep a Changelog format, `[Unreleased]` section ready)
- `scripts/release.sh` (stack-agnostic scaffold)
- `CONTRIBUTING.md` skeleton
- `features/BACKLOG.md`, `features/templates/FEATURE.md`, `features/ingest.sh` — legacy layout, only scaffolded when explicitly requested or migrating an existing project

### Decision records

`docs/decisions/<YYYYMMDD>-<slug>.md` holds repo-wide decisions that agents judge new work against. The slug is the id, so parallel branches don't collide on numbers. Each record moves through `proposed` → `accepted` → `superseded`.

- Pipeline skills propose records automatically when a plan, gate or brainstorm sets direction. Per-feature choices stay in the exec plan.
- Triage, plan review, brainstorm and `/feature-loop` read the accepted records and cite any conflict as `conflicts with docs/decisions/<YYYYMMDD>-<slug>.md`.
- Only the operator accepts or supersedes a record, by answering **Accept** when an agent offers it in chat. No CLI is needed.
- When you correct an agent, it proposes a record in the same session. If the mistake is a code pattern, the record carries a `forbid:` regex and `paths:`, and once you accept it, `hs-decision check` fails whenever the mistake comes back. `check` runs through `/feature-implement`'s build/test list and `/doc-garden`. It doesn't run in your CI unless you add it there.
- `/doc-garden` reports record drift and opens one PR pruning stale proposals and superseded records.
- An accepted record can stand in for the plan stop or the merge stop, and only through `hs-decision authorize`, which `/feature-loop` runs before each stop. A record opts in with `authorizes: plan` and/or `merge`.
  - **Plan stop:** a record with `authorizes: plan` and `plan_paths:` approves an `S` plan when the second opinion is `approve` at confidence ≥8, it has no must-fix items and no conflicts, and every file is in scope.
  - **Merge stop:** a record with `authorizes: merge` merges a PR whose gate passed, after the script re-runs every accepted `forbid:` check on the exact head. The merge-gate's decision-records dimension checks compliance on every PR. The script refuses any PR that touches `docs/decisions/`, `scripts/decisions/`, a `.gitattributes` file or a path listed under `merge_exclude:` in any accepted record.
  - **Which records count:** only records accepted on origin's default branch, fetched at that moment.
  - **Anything else escalates** to you. Every stand-in is reported as a PR comment or Decision log line, an `auto_approved` metric, and a summary line.

The `hs-decision` helper is installed to `~/.hivesmith/bin/`:

```bash
hs-decision list [--status accepted|proposed|superseded|all]
hs-decision propose --title '...' --source plan|gate|operator|manual [--origin '...'] [--tags a,b] \
    [--forbid 'ERE' --paths 'src,lib'] <<'BODY'
...
BODY
hs-decision accept <slug>            # operator only
hs-decision supersede <old> <new>  # operator only; also accepts <new>
hs-decision lint
hs-decision check                  # fail if code matches an accepted record's forbid:
hs-decision prune [--apply]        # superseded + proposals older than 30 days; dry run by default
hs-decision authorize merge --head <sha> --pr-base <branch>   # exit 0 = a record stands in for the merge stop
hs-decision authorize plan --complexity S --verdict approve --confidence 9 --must-fix 0 --conflicts 0 --files - < paths
```

`/hivesmith-init` scaffolds `docs/decisions/`. In an older project, the first `propose` creates the directory.

## Requirements

- `bash` 4+
- `git`
- `python3` (installer uses it to parse `agents.json`)

## Install

```bash
git clone https://github.com/lucascaro/hivesmith ~/.hivesmith
~/.hivesmith/install.sh
```

This symlinks each skill into every detected agent's skills directory (`~/.claude/skills/`, `~/.codex/skills/`, `~/.factory/skills/`, `~/.gemini/skills/`, `~/.copilot/skills/`, `~/.pi/agent/skills/`). Agents whose parent directory does not exist are skipped automatically.

> **Pi note.** Pi's project skill directory is `./.pi/skills` — not `./.pi/agent/skills` — so a `--local` install targets that path (declared as `local_skills_dir` in `agents.json`). Pi only loads **project** skills once you have trusted the project. If you already point Pi's `settings.json` `skills` array at another harness's directory (e.g. `~/.claude/skills`), drop that entry after installing, or the same hivesmith skills will be discovered from two roots.
>
> Pi discovers these as native Agent Skills. Invoke one interactively as `/skill:<installed-name>` (for example, `/skill:review-loop` with the default unprefixed install; with `--prefix hs-`, use `/skill:hs-review-loop`). Hivesmith's shared `allowed-tools` values use Claude tool names; Pi does not translate them. Configure the corresponding Pi tools yourself: `Read` → `read`, `Grep` → `grep`, `Glob` → `find`, `Edit` → `edit`, `Write` → `write`, and `Bash` → `bash`. Pi's built-ins are `read`, `bash`, `edit`, `write`, `grep`, `find`, and `ls`; configure the tools needed by your skills. Pi core does not provide Claude's `Agent`, `Skill`, or `AskUserQuestion` tools. Multi-agent steps use an agent/subagent tool only when your own Pi setup provides one; otherwise the skills fall back inline or ask you to continue explicitly. Hivesmith does not install an agent/subagent plugin. Host-specific hooks remain host-specific.

It also symlinks the bundled **subagent definitions** (`agents/*.md`) into harnesses that declare an `agents_dir` in `agents.json`. Today only Claude does, so those definitions land in `~/.claude/agents/`; Hivesmith does not install subagent support for Pi. Skills request parallel or isolated agents when the host exposes that capability, and otherwise use an inline fallback where safe. Subagent filenames are **not** affected by `--prefix` — they always install as `hs-reviewer.md` / `hs-validator.md`.

### Namespaced install (`--prefix`)

To avoid name collisions with other skills, install under a prefix:

```bash
~/.hivesmith/install.sh --prefix hs-
```

The installed skill names get the prefix (for example, `hs-feature-plan` and `hs-release`). Hosts with bare skill commands may show `/hs-feature-plan`; Pi invokes an unprefixed install as `/skill:feature-plan` and an `hs-`-prefixed install as `/skill:hs-feature-plan`. Cross-skill references inside each `SKILL.md` are rewritten where appropriate. The prefix is persisted to `~/.hivesmith.toml`, so `--update` and `--uninstall` don't need it re-passed. Pass `--prefix ""` to clear it on a later run.

### Local (per-project) install (`--local`)

By default the installer targets each detected harness's home directories. Pass `--local` to install into the **current project** instead. Skills go under that harness's project skill directory (for Pi, `./.pi/skills`); subagent definitions are linked only for harnesses that declare an `agents_dir` (currently Claude), so Pi gets skills but no Hivesmith-provided agents:

```bash
cd ~/code/my-project
~/.hivesmith/install.sh --local
```

On the first local install it detects which harness dirs already exist in the project (e.g. `./.claude`) and — when run interactively — asks which to install into. Pass `--agents` to choose non-interactively, and the choice is remembered:

```bash
~/.hivesmith/install.sh --local --agents claude,codex
```

Local scope keeps its **own** config file, `./.hivesmith.toml` (override with `HIVESMITH_LOCAL_CONFIG`), holding the remembered `agents = [...]`, any local `prefix`, and `disable`. It never reads or writes the global `~/.hivesmith.toml`. The upgrade-check opt-out is global-only, so `--upgrade-check` / `--no-upgrade-check` are rejected with `--local`. (The brain helper scripts and `hs-upgrade-check` still live at the global `~/.hivesmith/bin` — they're referenced by absolute path — and a local uninstall never touches them.)

> Contributors dogfooding a checkout should still use `scripts/dev-link-local.sh` (bare skill names, no prefix) — that's a separate developer tool, not the same as `--local`.

### Force overwrite (`--force`)

If a real file or a foreign symlink is sitting where a skill link should go, the installer skips it with a warning and leaves it untouched. Pass `--force` to overwrite such blockers (it only ever deletes the exact path inside the target dir):

```bash
~/.hivesmith/install.sh --force            # global
~/.hivesmith/install.sh --local --force    # project
```

### Inspect & validate (`--status`, `--doctor`)

`--status` prints a read-only summary of what's installed — per harness link counts, resolved prefix, brain-bin health, and upgrade-check state (and a warning, a `--doctor` failure, if a legacy auto-upgrade cron is still installed) — for both global and local scopes (narrow with `--global`/`--local`):

```bash
~/.hivesmith/install.sh --status
```

`--doctor` validates the installs, reporting any dangling (broken) hivesmith symlinks with a fix hint and exiting **non-zero** if problems are found — handy in CI:

```bash
~/.hivesmith/install.sh --doctor || echo "hivesmith needs repair"
```

Output is colored when writing to a terminal; color is disabled automatically when piped, when `NO_COLOR` is set, or with `--no-color`.

## Update

```bash
~/.hivesmith/install.sh --update
```

Runs `git pull --ff-only` in the clone, then re-runs itself from the freshly pulled `install.sh` to re-render and re-link.

### Upgrade check

You rarely need to run that by hand. A few front-door skills — `/brainstorm`, `/branch-sweep`, `/coordinator`, `/feature-loop`, `/feature-next`, `/pr-queue` and `/review-pr` — start by running `~/.hivesmith/bin/hs-upgrade-check`. When the clone is behind its upstream, the skill asks before doing anything else:

- **Upgrade now** — runs `install.sh --update`, then stops so you can reload or restart the session and invoke the skill again on the new version.
- **Ask me later** — no more prompts until tomorrow.
- **Not until the next upstream change** — no more prompts until upstream moves past the commit you declined.
- **Never ask again** — writes `upgrade_check = false` to `~/.hivesmith.toml`.

The check never waits on the network: it answers from the last fetch and, at most every 6 hours, starts a non-interactive `git fetch` in the background. It stays silent offline, on a branch with no upstream, in CI (`CI` set), and when `HIVESMITH_UPGRADE_CHECK=0`. Skills skip it when they can't ask you (print mode, subagents, unattended runs) or were handed off from another skill.

It is **on by default**. Opt out with `install.sh --no-upgrade-check` (same effect as "Never ask again"); re-enable with `install.sh --upgrade-check`. The opt-out survives re-installs and uninstalls.

The daily auto-upgrade cron this replaces is gone: the next global `install.sh` run removes an existing hivesmith crontab entry and the old `auto_upgrade` key, and `--auto-upgrade` / `--no-auto-upgrade` / `--no-auto-update` now exit with an error pointing here.

## Per-skill opt-out

Create `~/.hivesmith.toml` to skip skills globally or restrict an agent to a subset:

```toml
# skip a skill for all agents
disable = ["review-pr"]

# restrict one agent to specific skills
[agents.gemini]
only = ["feature-next", "feature-ingest"]
```

Re-run `install.sh` to apply. Removed skills are unlinked cleanly.

## Claude plugin install (Claude Code only)

If you only use Claude Code and prefer the native plugin flow:

```
/plugin marketplace add lucascaro/hivesmith
/plugin install hivesmith@hivesmith
```

Skills are invokable as `/hivesmith:feature-next`, etc.

## Per-project scaffolding

Inside any repo, run `/hivesmith-init`. It will:

1. Ask which pieces to scaffold (`docs/` system-of-record tree, top-level stubs, `AGENTS.md`, `scripts/release.sh`, `CONTRIBUTING.md`, optional legacy `features/` layout)
2. Copy them in with safe defaults
3. Refuse to overwrite existing files without `--force`

After scaffolding:

1. Edit `AGENTS.md` to fill in the module map and build/test commands.
2. Edit `golden-principles.md` to define the rules `/gc-sweep` will enforce (start with 5–10 principles).
3. Edit `DESIGN.md` to document domains and layers.
4. Run `/feature-next` to see the pipeline status and get your first recommended action.

### Migrating an existing project

If you already have the legacy `features/` layout, run:

```
/hivesmith-init --migrate
```

This splits each `features/<state>/<NNN>-*.md` file into a product spec (`docs/product-specs/`) and an exec plan (`docs/exec-plans/{active,completed}/`), preserving the Decision log and Progress sections verbatim. The legacy `features/` directory is left untouched as a fallback; the pipeline reads `docs/` first and falls back to `features/` for one release.

## Uninstall

```bash
~/.hivesmith/install.sh --uninstall            # global
~/.hivesmith/install.sh --uninstall --local    # current project only
```

Removes every hivesmith symlink from the targeted scope's agent directories (ownership-checked, so it also clears prefixed links without re-passing `--prefix`). A global uninstall additionally removes the rendered-prefix tree, the `~/.hivesmith/bin` helpers (including `hs-upgrade-check`), the upgrade-check state in `~/.hivesmith/upgrade-check/`, and any legacy auto-upgrade cron; it keeps an `upgrade_check = false` opt-out so a reinstall stays quiet. A local uninstall touches none of those. The `~/.hivesmith` clone is preserved; `rm -rf ~/.hivesmith` to remove it entirely.

## Contributing

PRs welcome. See [CONTRIBUTING.md](./CONTRIBUTING.md) for development setup, skill authoring conventions, and the PR process.

Security issues: please use [GitHub's private vulnerability reporting](https://github.com/lucascaro/hivesmith/security/advisories/new) — see [SECURITY.md](./SECURITY.md).

## License

MIT — see [LICENSE](./LICENSE).
