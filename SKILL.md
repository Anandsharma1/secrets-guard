---
name: secrets-guard
description: Use when the user wants to install defense-in-depth secret-scanning protection into a git repo — blocks API keys, passwords, and tokens from being written by the agent (via Claude PreToolUse hook), committed locally (via git pre-commit + gitleaks), or pushed to GitHub (via TruffleHog + gitleaks CI jobs). Includes a branch-protection verifier. Triggered by "install secrets-guard", "prevent secret commits", "set up gitleaks", "stop me from committing API keys", "scan this repo for leaked keys".
---

# secrets-guard

Installs a layered secret-protection stack into any git repo:
1. **Claude Code PreToolUse hook** (agent-time guardrail)
2. **git native pre-commit hook + gitleaks** (commit-time guardrail)
3. **GitHub Actions + TruffleHog (verified) + gitleaks** (push-time detection)
4. **Branch protection + required status check** (enforcement — user must configure once in GitHub UI; `check-branch-protection` verifies)

Layers 1-3 install automatically. Layer 4 is verified, not auto-configured.

## When to use

- User wants to scan local code for secrets (primary use case).
- User wants to scan git history for leaked credentials (`--history`).
- User wants to stop secrets from being committed to a git repo.
- User is onboarding a new repo and wants defense-in-depth set up.
- User wants Claude Code to refuse to write secrets into files.

**Do not use** for scanning downloaded code for malware — that's
`repo-safety-scan`. secrets-guard protects your own repos.

## Honest positioning

The local hooks (layers 1 and 2) are **guardrails**, not enforcement:
they prevent accidental leaks by cooperating users. `git commit --no-verify`
bypasses the pre-commit hook. Claude's Bash heredoc writes bypass the
PreToolUse hook. True enforcement comes from GitHub branch protection
with required CI checks (layer 4).

## Invocation

```bash
# Scan local files for secrets (primary use case)
bin/secrets-guard scan <target-repo>

# Scan git commit history for leaked secrets
bin/secrets-guard scan <target-repo> --history

# Install all auto-installable layers
bin/secrets-guard install <target-repo>

# Selective install
bin/secrets-guard install <target> --no-ci --no-agent-hook
bin/secrets-guard install <target> --force            # overwrite with backup
bin/secrets-guard install <target> --post-install-scan

# Check host tools + Bash version
bin/secrets-guard preflight

# Verify GitHub branch protection (enforcement layer)
bin/secrets-guard check-branch-protection <owner>/<repo> --branch=main

# Reverse install with integrity check
bin/secrets-guard uninstall <target-repo>
bin/secrets-guard uninstall <target-repo> --force     # delete user-edited files

# Machine-readable output
bin/secrets-guard --json scan <target-repo>
```

## How Claude should use this skill

1. **Default to current project.** Use the current working directory as
   the target repo unless the user specifies a different path. Confirm
   it's a git working-tree root.
2. **Scan is the primary action.** When the user asks to "scan",
   "check for secrets", or similar, run `bin/secrets-guard scan <target>`.
   This scans local files by default. Only add `--history` if the user
   explicitly asks about git history or leaked credentials in past commits.
3. **For installing protection layers:** run preflight first
   (`bin/secrets-guard preflight`), show raw output. If optional tools
   are missing, ask the user if they want to install them. Then run
   `bin/secrets-guard install <target> --post-install-scan`.
4. **Remind about branch protection.** After install, tell the user:
   *"Local hooks are guardrails — for enforcement, set up branch
   protection with `secrets-guard check-branch-protection <owner>/<repo>`."*
5. **Show raw output** from all commands — do not paraphrase or
   summarize tool output.
6. **Never run `install` against a repo you don't own** without
   explicit user confirmation.

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | ok / clean |
| 1 | misuse (bad args, not a git repo) |
| 2 | required dependency missing |
| 3 | findings (scan found secrets) |
| 4 | conflict (file exists, use --force) |
| 5 | policy violation (branch protection) |
| 10 | internal error |

## Output

All commands emit human-readable logs to stdout/stderr. Add `--json`
for schema-v1 structured output (schemas in `schemas/*.v1.json`).

## Prerequisites

**Required on host:** git, jq.
**Strongly recommended:** gitleaks, pre-commit, trufflehog, gh.
**Platform:** Linux, macOS (Bash ≥ 4.0). Windows via WSL2.

See `references/installation.md`.

## References

- `references/installation.md` — prerequisite install commands
- `references/threat_taxonomy.md` — what we detect and why
- `references/tuning_playbook.md` — false-positive handling, custom rules
- `references/branch_protection.md` — GitHub branch protection setup
