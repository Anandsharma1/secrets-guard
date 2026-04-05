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
# One-time: clone secrets-guard
git clone https://github.com/Anandsharma1/secrets-guard.git ~/.claude/skills/secrets-guard

# Check your host
~/.claude/skills/secrets-guard/bin/secrets-guard preflight

# Install protection into a target repo
~/.claude/skills/secrets-guard/bin/secrets-guard install ~/Projects/my-repo

# Verify GitHub branch protection (layer 4)
~/.claude/skills/secrets-guard/bin/secrets-guard check-branch-protection myuser/my-repo
```

After install, every `git commit` in the target runs gitleaks before
accepting — regardless of whether you, Claude, Codex, VS Code, or CI
invoked it (unless `--no-verify` is used).

## Prerequisites

**Required:** `git`, `jq`
**Strongly recommended:** `gitleaks`, `pre-commit`, `trufflehog`, `gh`
**Platform:** Linux, macOS (Bash ≥ 4.0). Windows via WSL2.

```bash
# macOS
brew install jq gitleaks pre-commit trufflehog gh

# Linux (Debian/Ubuntu)
sudo apt-get install jq
# gitleaks, trufflehog, pre-commit — see references/installation.md
```

## Commands

```bash
bin/secrets-guard install <target>           # install all auto-layers
  --no-ci                                    # skip GH Actions
  --no-agent-hook                            # skip Claude hook
  --force                                    # overwrite with backup
  --post-install-scan                        # run history scan after install
bin/secrets-guard uninstall <target>         # reverse install (hash-checked)
  --force                                    # delete user-modified files
bin/secrets-guard scan <target>              # one-shot history scan
bin/secrets-guard preflight                  # host + Bash check
bin/secrets-guard check-branch-protection <owner>/<repo>
bin/secrets-guard --json <any-command>       # schema-v1 JSON output
```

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

## What gets written into your target repo

| File | Layer | Content |
|------|-------|---------|
| `.pre-commit-config.yaml` | 2 | Pinned gitleaks hook |
| `.gitleaks.toml` | 2 | Rules + allowlist (extends 150+ defaults + our additions) |
| `.github/workflows/secret-scan.yml` | 3 | TruffleHog verified + gitleaks parallel jobs |
| `.claude/hooks/block-secrets.sh` | 1 | PreToolUse hook script |
| `.claude/settings.json` | 1 | Merged with your existing hooks (backup saved) |
| `.secrets-guard-manifest` | — | Tracks what install wrote (hash-verified on uninstall) |

All paths in the target repo; all files reversible via `uninstall`.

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

38 tests covering install, uninstall, scan, hooks, preflight,
branch-protection, JSON schemas, end-to-end commit blocking, and the
`--no-verify` bypass documentation. Tests SKIP cleanly when gitleaks /
pre-commit are missing.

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
