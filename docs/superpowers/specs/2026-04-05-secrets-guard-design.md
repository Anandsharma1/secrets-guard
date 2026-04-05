# secrets-guard — Design Spec

**Date:** 2026-04-05
**Owner:** Anandsharma1
**Status:** Design approved, pending implementation plan

## Purpose

A reusable tool that installs defense-in-depth secret protection into any
git repo — blocking API keys, passwords, tokens, and credentials from
landing in code, commits, or GitHub. Public, MIT-licensed, sibling to
`repo-safety-scan/` in the same `Security/` workspace.

`repo-safety-scan` = inbound audit (scan what you download).
`secrets-guard` = outbound prevent (guard what you commit).

## Goals

- **One-command install** into any target git repo.
- **Universal commit-time blocking** via git's native `pre-commit` hook —
  fires regardless of who drives the commit (human, Claude, Codex, IDE, CI).
- **Agent-time blocking** via Claude Code `PreToolUse` hook — stops
  Claude from writing secrets to files before they ever reach `git add`.
- **Server-side safety net** via GitHub Actions running TruffleHog
  `--only-verified`.
- **Composable**: single CLI with structured output so orchestrator skills
  can call it as a pipeline step.
- **Idempotent installer** — re-running is safe; `--force` required to
  overwrite user edits; `uninstall` reverses changes.

## Non-goals (v1)

- No baseline generation for existing repo noise (`.secrets.baseline`
  model). Deferred to v2.
- No Codex-specific in-agent hook. Codex commits still trip the git
  `pre-commit` hook (universal layer). Document this; revisit when
  Codex's hook API stabilizes.
- No post-install history scan by default — offered interactively, not
  blocking.
- No custom detection engine. We orchestrate existing tools
  (gitleaks, trufflehog, pre-commit), we don't reinvent them.
- No cloud service integration (ggshield, GitHub Advanced Security).

## Defense layers

| # | Layer | Mechanism | Fires on |
|---|-------|-----------|----------|
| 1 | Agent-time | Claude Code `PreToolUse` hook on Edit\|Write | Claude attempts to write a file |
| 2 | Commit-time | git-native `pre-commit` hook running gitleaks | Any `git commit` in the repo |
| 3 | Push-time | GitHub Actions running TruffleHog `--only-verified` | `push` / `pull_request` to GitHub |

All three install by default; each layer can be skipped with
`--no-agent-hook`, `--no-ci` flags.

## Architecture

### Repo layout

```
secrets-guard/
├── SKILL.md                        # Claude Code skill manifest
├── README.md
├── SECURITY.md
├── LICENSE                         # MIT
├── bin/secrets-guard               # portable shell dispatcher (subcommand CLI)
├── lib/
│   ├── install.sh                  # writes templates into target repo, runs pre-commit install
│   ├── uninstall.sh                # reverses install
│   ├── scan.sh                     # one-shot history scan via gitleaks
│   ├── preflight.sh                # checks gitleaks/pre-commit/trufflehog presence
│   └── render_report.py            # unified markdown/JSON report
├── templates/
│   ├── pre-commit-config.yaml      # gitleaks pinned by tag
│   ├── gitleaks.toml               # extends defaults + custom rules + allowlist skeleton
│   ├── github-workflow.yml         # trufflehog --only-verified on push/PR
│   └── claude-hook-block-secrets.sh  # PreToolUse hook script
├── rules/custom.toml               # Anthropic keys, HF tokens, env-var patterns not in defaults
├── references/
│   ├── installation.md             # prerequisite install commands (gitleaks, pre-commit, trufflehog)
│   ├── threat_taxonomy.md          # what we detect and why
│   └── tuning_playbook.md          # allowlist, custom rules, dealing with false positives
└── tests/
    ├── fixtures/                   # synthetic target repos (with/without secrets, with allowlisted secrets)
    └── run_tests.sh                # regression harness
```

### CLI surface

```bash
bin/secrets-guard install <target-repo>              # wire all 3 layers
bin/secrets-guard install <target> --no-ci           # skip GitHub Actions
bin/secrets-guard install <target> --no-agent-hook   # skip Claude hook
bin/secrets-guard install <target> --force           # overwrite existing config files
bin/secrets-guard scan <target-repo>                 # one-shot history scan; works standalone, no install required
bin/secrets-guard preflight                          # check tool availability on host
bin/secrets-guard uninstall <target-repo>            # reverse what install wrote
bin/secrets-guard --json <subcommand> ...            # structured output for pipelines
```

Exit codes:
- `0` clean / success
- `1` tool/environment error (gitleaks missing, target not a git repo, etc.)
- `2` secrets found / install would overwrite without `--force`

## Templates written into target repos

### `.pre-commit-config.yaml`
Installs gitleaks as a git pre-commit hook via the `pre-commit` framework
(pre-commit.com). Pinned by tag for reproducibility. After copying,
installer runs `pre-commit install` inside target to create
`.git/hooks/pre-commit`.

### `.gitleaks.toml`
Extends gitleaks defaults (150+ built-in rules covering AWS, GCP, Stripe,
GitHub, OpenAI, Slack, etc.) plus our custom rules from `rules/custom.toml`.
Ships with a minimal allowlist: test fixtures, `.example`/`.sample`
files, common dummy-key strings. Users extend per-repo.

### `.github/workflows/secret-scan.yml`
GitHub Actions workflow running TruffleHog with `--only-verified`:
trufflehog pings the credential provider to confirm the secret is live,
so reported findings are near-zero-false-positive and must be rotated.
Uses `fetch-depth: 0` for full-history diff scanning.

### `.claude/hooks/block-secrets.sh` + `.claude/settings.json` merge
`PreToolUse` hook on `Edit|Write` tools. Reads tool input from stdin,
pipes content to `gitleaks stdin`, exits 2 to block if a secret is found.
Fail-open if gitleaks binary is missing (doesn't block Claude for tool
absence; the git hook layer is the real gate). Installer **merges** the
hook entry into any existing `.claude/settings.json`, preserving other
hooks.

## Detection rules & allowlist strategy

- **Baseline**: gitleaks' built-in rules (`useDefault = true`).
- **Additions** (`rules/custom.toml`): Anthropic API keys (`sk-ant-…`),
  HuggingFace tokens (`hf_…`), generic env-var capture
  (`ANTHROPIC_API_KEY=…`, `OPENAI_API_KEY=…`), Azure OpenAI endpoint keys.
  OpenAI, AWS, GCP, Stripe, GitHub, Slack already covered by defaults.
- **Allowlist skeleton**: `tests?/fixtures/.*`, `*.example`, `*.sample`,
  `.gitleaks.toml` itself, common dummy strings (`your-key-here`,
  `EXAMPLE_KEY`, `dummy-*-key`).
- **Tuning guidance** in `references/tuning_playbook.md`: how to allow
  specific commit hashes (for historical secrets already rotated), how
  to whitelist specific lines, how to add project-specific rules.

## Distribution & installation

**Convention chosen**: git-clone + shell dispatcher (matches
`repo-safety-scan`, matches gitleaks/trufflehog's own distribution).

**Why not npm/npx**: tool wraps Go binaries (gitleaks, trufflehog) and a
Python package (pre-commit); no native JS ecosystem to lean into. Node
would be a purely artificial dependency.

**Why not pipx (v1)**: gitleaks itself isn't installable via pipx, so
pipx would package only half the tool. Deferred.

**User's one-time setup:**
```bash
git clone https://github.com/Anandsharma1/secrets-guard.git ~/.claude/skills/secrets-guard
```
This single clone provides both the `SKILL.md` (so Claude discovers and
invokes the skill) and `bin/secrets-guard` (the CLI).

**Future packaging** (v2+): Homebrew tap, pipx wrapper, Claude Code plugin
marketplace entry.

## Safety properties

- **No target code execution.** Installer never runs `pip install`,
  `npm install`, `make`, or scripts from target repo. Only copies files
  and invokes `pre-commit install` (which modifies `.git/hooks/` only).
- **Idempotent.** Re-running install without `--force` skips files that
  already exist with matching content; warns on files with divergent
  content.
- **Reversible.** `uninstall` removes exactly what `install` wrote;
  tracks installed paths in a `.secrets-guard-manifest` file in target.
- **No network calls** on install (except `pre-commit install` pulling
  pinned hook repo, which is `pre-commit`'s documented behavior).

## Testing strategy

Regression suite in `tests/run_tests.sh` with synthetic fixtures in
`tests/fixtures/`:

1. **Install into clean repo** → expected files present, `.git/hooks/pre-commit` wired, target `.claude/settings.json` contains our hook entry merged with any prior content.
2. **Install + commit with planted secret** → commit blocked, correct error message, exit 2.
3. **Install + commit with allowlisted content** → commit succeeds.
4. **Install + Claude hook stdin with secret** → blocks, exit 2.
5. **Install + Claude hook stdin clean** → allows, exit 0.
6. **Install + Claude hook without gitleaks on PATH** → fail-open, exit 0, warning emitted.
7. **Scan on repo with historical secret** → finds it, correct file:line reporting.
8. **Preflight when tools missing** → exits 1, correct diagnostics naming missing tools.
9. **Uninstall** → reverses all changes, manifest consumed, idempotent.
10. **Install with `--no-ci --no-agent-hook`** → only git hook wired; other layers absent.
11. **Install on non-git target** → exits 1 with clear error.
12. **Install with `--force` overwrites existing `.gitleaks.toml`**; install without `--force` warns and skips.

Tests use real `gitleaks` when present; skip verified scenarios (and say
so) when it's missing. CI runs `bash tests/run_tests.sh` against a matrix
of scanner presence/absence.

## Open questions / future work

- **Baseline mode (v2)** — generate `.secrets.baseline` from existing
  repo history so onboarding noisy repos doesn't require fixing everything
  upfront.
- **Codex hook** — revisit once Codex's pre-write hook API is stable.
- **Interactive install** — prompt for project language, offer to run
  one-shot history scan post-install and surface findings.
- **Published marketplace entry** — list on a Claude Code plugins
  marketplace once v1 is stable.
- **`bin/secrets-guard update <target>`** — refresh pinned tool
  versions in target's pre-commit config.

## Decisions log

| # | Decision | Reason |
|---|----------|--------|
| 1 | New standalone repo `secrets-guard/` (not a skill inside repo-safety-scan) | Different job: prevent vs audit. Independent lifecycle. Clearer mental model. |
| 2 | gitleaks for commit-time | Fast, offline, 150+ rules, trivial pre-commit integration, active 2026 maintenance (25k⭐). |
| 3 | trufflehog `--only-verified` for CI | Near-zero FPs on CI; any finding is a real live credential requiring rotation. |
| 4 | `PreToolUse` on Edit\|Write (not PreCommit) for Claude layer | Anthropic closed the PreCommit hook proposal (anthropics/claude-code#4834); PreToolUse is the supported path. |
| 5 | git-clone distribution | Matches repo-safety-scan + gitleaks/trufflehog conventions; tool wraps non-JS binaries. |
| 6 | Skip Codex-specific hook in v1 | Codex commits still trip git pre-commit (universal). Avoids betting on unstable Codex API. |
| 7 | Fail-open Claude hook when gitleaks missing | UX: don't block Claude for tool absence. Git hook is the real gate anyway. |
| 8 | No `.secrets.baseline` in v1 | Scope control. Add when a user needs it. |
| 9 | Merge into `.claude/settings.json` (not overwrite) | Preserves user's other hooks / settings. |
| 10 | All 3 layers on by default; `--no-*` flags to opt out | Secure default; user opts down, not up. |
