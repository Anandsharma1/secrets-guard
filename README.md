# secrets-guard

A git-clone-and-go tool that installs a layered secret-protection stack
into any git repo. Stops API keys, passwords, and tokens from being
written by an agent, committed locally, or pushed to GitHub.

> **Guardrails, not guarantees.** Local hooks are bypassable
> (`git commit --no-verify`). True enforcement comes from GitHub branch
> protection with required CI checks. secrets-guard installs the
> guardrails AND helps you verify the enforcement.

## The four layers

| # | Layer | Mechanism | Bypassable? |
|---|-------|-----------|-------------|
| 1 | Agent-time guardrail | Claude Code `PreToolUse` hook on Edit\|Write | Yes (Bash heredoc, non-Claude agents) |
| 2 | Commit-time guardrail | git pre-commit + gitleaks (150+ rules) | Yes (`--no-verify`) |
| 3 | Push-time detection | GitHub Actions: TruffleHog verified + gitleaks | Detect-only |
| 4 | **Enforcement** | Protected branch + required `secret-scan` status check | **Not without admin access** |

Layers 1-3 install automatically. Layer 4 you configure once in GitHub
(or via `gh`), then use `check-branch-protection` to verify.

## Quick start

```bash
# Clone and install as a Claude Code skill
git clone https://github.com/Anandsharma1/secrets-guard.git
cd secrets-guard
./install.sh
```

The installer:
1. **Checks all prerequisites upfront** — reports every tool's status
   (found/missing) in one pass, with platform-specific install commands
   for anything missing.
2. **Copies the skill** into `~/.claude/skills/secrets-guard/` so Claude
   Code discovers it automatically.
3. **Installs Layer 1 globally** — copies the PreToolUse hook to
   `~/.claude/hooks/block-secrets.sh` and registers it in
   `~/.claude/settings.json`. This protects all repos immediately — Claude
   Code will block secret writes in every project.
4. **Links the binary** to `~/.local/bin/secrets-guard` for CLI use.
5. **Writes metadata** (`.meta.json`) for version tracking and updates.
6. **Verifies** the installation via preflight.

After install, you can scan any repo and optionally add per-repo protection:

```bash
# Scan local files for secrets (works immediately, no per-repo setup needed)
secrets-guard scan ~/Projects/my-repo

# Add per-repo commit-time + CI protection (layers 2-3)
secrets-guard install ~/Projects/my-repo

# Verify GitHub branch protection (layer 4)
secrets-guard check-branch-protection myuser/my-repo
```

### Installer options

```bash
./install.sh                 # install (skips if same version already installed)
./install.sh --install-deps  # auto-install missing optional tools, then install
./install.sh --force         # reinstall (backs up existing first)
./install.sh --no-path       # skip ~/.local/bin symlink
./install.sh --version       # show source vs installed version + timestamps
./install.sh --uninstall     # remove skill + global hook + PATH symlink
```

### Update flow

The installer reads `VERSION` from the source and `.meta.json` from the
installed copy. On re-run:
- **Same version** → skips ("already up to date").
- **Different version** → replaces in place, preserves `installed_at`.
- **No metadata** (pre-version install) → requires `--force`.

## Prerequisites

**Required:** `git`, `jq`, `bash >= 4.0`
**Strongly recommended:** `gitleaks`, `pre-commit`, `trufflehog`, `gh`
**Platform:** Linux, macOS. Windows via WSL2.

The installer checks all tools upfront and reports their status:

```
[ok]    git (required)
[ok]    jq (required)
[ok]    gitleaks (optional)
[ok]    pre-commit (optional)
[MISS]  trufflehog (optional)
[ok]    gh (optional)
```

Missing optional tools show platform-specific install commands.
Use `--install-deps` to auto-install them, or install manually and
re-run. The skill installs either way — missing optional tools mean
degraded protection (fewer layers active), not a failed install.

For manual install commands, see `references/installation.md`.

## Commands

Once installed, protect repos with the `secrets-guard` CLI:

```bash
secrets-guard scan <target>                 # scan local files for secrets
  --history                                 # scan git commit history instead
secrets-guard install <target>              # install all auto-layers
  --no-ci                                   # skip GH Actions
  --no-agent-hook                           # skip Claude hook
  --force                                   # overwrite with backup
  --post-install-scan                       # run history scan after install
secrets-guard uninstall <target>            # reverse install (hash-checked)
  --force                                   # delete user-modified files
secrets-guard preflight                     # host + Bash check
secrets-guard check-branch-protection <owner>/<repo>
secrets-guard --json <any-command>          # schema-v1 JSON output
```

For machine consumers, JSON contracts are versioned in `schemas/*.v1.json`.

### Exit codes

| Code | Meaning |
|------|---------|
| 0 | ok / clean |
| 1 | misuse (bad args, not a git repo) |
| 2 | required dependency missing |
| 3 | findings (scan found secrets) |
| 4 | conflict (file exists, use --force) |
| 5 | policy violation (branch protection) |
| 10 | internal error |

## What gets installed where

### Global (by `install.sh`, once)

| File | Layer | Content |
|------|-------|---------|
| `~/.claude/hooks/block-secrets.sh` | 1 | PreToolUse hook script |
| `~/.claude/settings.json` | 1 | Hook registered (merged, backup saved) |
| `~/.claude/skills/secrets-guard/` | — | Skill + binary + runtime files |
| `~/.local/bin/secrets-guard` | — | Symlink to binary |

Layer 1 protects all repos immediately — Claude Code blocks secret
writes in every project without any per-repo setup.

### Per-repo (by `secrets-guard install <target>`)

| File | Layer | Content |
|------|-------|---------|
| `.pre-commit-config.yaml` | 2 | Pinned gitleaks hook |
| `.gitleaks.toml` | 2 | Rules + allowlist (extends 150+ defaults + our additions) |
| `.github/workflows/secret-scan.yml` | 3 | TruffleHog verified + gitleaks parallel jobs |
| `.secrets-guard-manifest` | — | Tracks what install wrote (hash-verified on uninstall) |

All per-repo files are reversible via `secrets-guard uninstall`.
The install also wires `.git/hooks/pre-commit`; uninstall removes it
when `pre-commit` is available.

After per-repo install, every `git commit` runs gitleaks before
accepting — regardless of whether you, Claude, Codex, VS Code, or CI
invoked it (unless `--no-verify` is used).

## Safety properties

- **No target code execution.** Installer never runs `pip install`,
  `npm install`, `make`, or scripts from the target repo.
- **Idempotent.** Hash-verified skips, no duplicate hook entries on re-run.
- **Integrity-checked uninstall.** Refuses to delete user-edited files
  unless `--force`.
- **Backups before destructive ops.** Timestamped backups created before
  any file is overwritten (`--force`) or `.claude/settings.json` is merged.
- **Auditable.** Manifest records SHA-256 of every touched file.

## Custom rules

secrets-guard extends gitleaks defaults with rules for:
- Anthropic API keys (`sk-ant-api03-*`)
- OpenAI keys (`sk-*`, `sk-proj-*`)
- Hugging Face tokens (`hf_*`)
- Azure OpenAI endpoint keys
- Env-var captures (`ANTHROPIC_API_KEY=`, `OPENAI_API_KEY=`)

See `rules/custom.toml` and `references/threat_taxonomy.md` for the full list.

## Tuning

See `references/tuning_playbook.md` for:
- Allowlisting paths / patterns / commit hashes
- Adding custom rules for services gitleaks defaults miss
- Disabling specific default rules
- Warn-only mode for the Claude hook

## Testing

```bash
bash tests/run_tests.sh
```

52 tests covering install, uninstall, scan, hooks, preflight,
branch-protection, JSON schemas, end-to-end commit blocking, and the
`--no-verify` bypass documentation. Tests SKIP cleanly when gitleaks /
pre-commit are missing.

## Open source usage

- Public repo hygiene:
  - report vulnerabilities privately (see `SECURITY.md`)
  - use issues for false positives, tuning, and feature requests
- Contributor workflow:
  - see [CONTRIBUTING.md](./CONTRIBUTING.md) for branch, test, and PR expectations
  - see [CODE_OF_CONDUCT.md](./CODE_OF_CONDUCT.md) for community standards
- Scope statement:
  - local hooks are guardrails; enforcement requires branch protection
  - this tool is designed for accidental secret leaks, not malicious insiders

## Acknowledgements

secrets-guard is composition, not reinvention. It orchestrates:

- [**gitleaks**](https://github.com/gitleaks/gitleaks) (MIT) — regex+entropy secret detection
- [**trufflehog**](https://github.com/trufflesecurity/trufflehog) (AGPL-3.0) — verified credential detection
- [**pre-commit**](https://pre-commit.com/) (MIT) — git hook framework
- [**jq**](https://jqlang.github.io/jq/) (MIT) — JSON processor for settings merges

## License

[MIT](./LICENSE) — do whatever, no warranty.

## Security

See [SECURITY.md](./SECURITY.md) for how to report vulnerabilities in
secrets-guard itself.
