---
name: secrets-guard
description: Use when the user wants to scan code for secrets, install secret-scanning protection into a git repo, or check for leaked credentials. Triggered by "scan for secrets", "check for API keys", "install secrets-guard", "prevent secret commits", "set up gitleaks", "stop me from committing API keys".
---

# secrets-guard

Defense-in-depth secret protection for git repos:

1. **Claude Code PreToolUse hook** — agent-time guardrail (user-level,
   installed globally by `install.sh`, protects all repos)
2. **git pre-commit hook + gitleaks** — commit-time guardrail (per-repo)
3. **GitHub Actions + TruffleHog + gitleaks** — push-time detection (per-repo)
4. **Branch protection + required status check** — enforcement (user
   configures in GitHub UI; `check-branch-protection` verifies)

Layer 1 is installed globally with the skill. Layers 2-3 are per-repo
because git hooks and CI workflows live inside each repository.

## When to use

- User wants to scan local code for secrets (primary use case).
- User wants to scan git history for leaked credentials (`--history`).
- User wants to install commit-time / push-time protection into a repo.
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

# Install per-repo layers (pre-commit + CI)
bin/secrets-guard install <target-repo>
bin/secrets-guard install <target> --no-ci            # skip CI workflow
bin/secrets-guard install <target> --no-agent-hook    # skip repo-level hook (global hook covers it)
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
   the target repo unless the user specifies a different path.

2. **Scan is the primary action.** When the user asks to "scan",
   "check for secrets", or similar, run `bin/secrets-guard scan <target>`.
   This scans local files by default. Only add `--history` if the user
   explicitly asks about git history or leaked credentials in past commits.

3. **For installing per-repo protection, confirm each layer with the
   user before proceeding.** Present what will be installed and ask:

   > I'll install secret-scanning protection into this repo. Here's
   > what each layer does:
   >
   > - **Pre-commit hook + gitleaks config** — blocks secrets at
   >   `git commit` time. Creates `.pre-commit-config.yaml`,
   >   `.gitleaks.toml`, wires `.git/hooks/pre-commit`.
   > - **GitHub Actions CI workflow** — scans on push with TruffleHog
   >   + gitleaks. Creates `.github/workflows/secret-scan.yml`.
   > - **Post-install scan** — scans existing files for secrets.
   >
   > Which layers do you want? (all / just pre-commit / just CI /
   > skip post-install scan)

   Then run the appropriate command:
   - All: `bin/secrets-guard install <target> --no-agent-hook --post-install-scan`
   - No CI: `bin/secrets-guard install <target> --no-ci --no-agent-hook`
   - No pre-commit: not supported — suggest manual gitleaks config

   Note: always pass `--no-agent-hook` for per-repo installs because
   the global Claude hook (Layer 1) already covers agent-time protection.
   A per-repo hook would be redundant.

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
