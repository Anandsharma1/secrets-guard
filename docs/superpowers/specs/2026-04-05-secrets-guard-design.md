# secrets-guard — Design Spec

> **Status note (public repo):** this file is a historical design artifact.
> Canonical current behavior lives in `README.md`, `references/*`, and the
> executable code/tests under `lib/`, `templates/`, and `tests/`.

**Date:** 2026-04-05
**Owner:** Anandsharma1
**Status:** Revised after adversarial review — implementation pending
**Revision:** 2 (addresses 12 review concerns; see "Revision notes" at end)

## Purpose

A tool that installs layered secret protection into any git repo —
reducing the chance that API keys, passwords, tokens, and credentials
land in code, commits, or GitHub. Public, MIT-licensed, sibling to
`repo-safety-scan/` in the same `Security/` workspace.

`repo-safety-scan` = inbound audit (scan what you download).
`secrets-guard` = outbound prevent (guard what you commit).

## Security posture: guardrails vs enforcement

secrets-guard is honest about what each layer can actually enforce.

**Guardrails** (bypassable, best-effort; stop accidental leaks by
cooperating users):
- Claude `PreToolUse` hook — stops Claude-driven writes. Bypassable by
  Claude's Bash-heredoc writes, by `--no-agent-hook` install, and by
  any non-Claude agent.
- git `pre-commit` hook via gitleaks — stops ordinary commits.
  Bypassable by `git commit --no-verify`, by not running
  `pre-commit install`, and by staging secrets via `git update-index`.

**Enforcement** (hard boundary; stops determined bypass attempts before
secrets reach the shared codebase):
- GitHub Actions secret-scan job + **protected branch with required
  status check** — a commit can land on `main` only if the CI job passes.
  `--no-verify` locally doesn't help: the CI job runs against the
  pushed commit regardless.

**Operating assumption:** secrets-guard defends against *accidental
leaks by good-faith contributors*. A determined attacker with repo
write access can bypass all three layers. The tool's goal is to make
accidental leaks expensive and obvious, not to stop malicious intent.

## Goals

- **One-command install** into any target git repo.
- **Commit-time guardrail** via git `pre-commit` + gitleaks — fires on
  every cooperating `git commit`, regardless of who drives it.
- **Agent-time guardrail** via Claude Code `PreToolUse` hook.
- **Server-side enforcement** via GitHub Actions + **required status
  check on protected branches**. secrets-guard ships the workflow and a
  `check-branch-protection` command that verifies the branch-protection
  piece; it does NOT auto-configure it (needs a PAT with `admin:repo`).
- **Composable**: single CLI + versioned JSON schemas for each
  command's output, so orchestrator skills can consume results safely.
- **Idempotent installer** — re-running is safe; `--force` overrides
  conflicts; `uninstall` reverses changes with integrity checking.

## Non-goals (v1)

- No automatic configuration of branch protection (provide `check`
  command + documented manual step only — auto-configure needs a PAT
  with `admin:repo` scope, which we don't want to require).
- No baseline generation for existing repo noise (`.secrets.baseline`
  model). Deferred to v2.
- No Codex-specific in-agent hook. Codex commits trip the git
  `pre-commit` hook (same guardrail applies). Revisit when Codex's
  hook API stabilizes.
- No custom detection engine. We orchestrate existing tools, we don't
  reinvent them.
- No cloud service integration (ggshield, GitHub Advanced Security).
- No Windows-native support. Windows users run under WSL.

## Platform support

| Platform | Status | Notes |
|----------|--------|-------|
| Linux (x86_64, arm64) | First-class | Tested on Ubuntu 22.04+ |
| macOS (Intel + Apple Silicon) | First-class | Tested on macOS 13+ |
| Windows (WSL2) | Supported | Treated as Linux |
| Windows (native, Git Bash) | Not supported v1 | May work; untested; no support |
| Bash version | **≥ 4.0 required** | macOS system bash is 3.x — user must `brew install bash` or use a newer shell |

`bin/secrets-guard` includes a `#!/usr/bin/env bash` shebang and checks
`$BASH_VERSINFO` at startup, exiting with a helpful message on Bash 3.x.

## Defense layers (full picture)

| # | Layer | Mechanism | Fires on | Bypassable? |
|---|-------|-----------|----------|-------------|
| 1 | Agent-time guardrail | Claude Code `PreToolUse` on Edit\|Write | Claude-driven file write | Yes — Bash heredoc, non-Claude agents, `--no-agent-hook` |
| 2 | Commit-time guardrail | git-native `pre-commit` + gitleaks | Every `git commit` (cooperating) | Yes — `--no-verify`, skipping `pre-commit install`, stash manipulation |
| 3 | Push-time detection | GitHub Actions + TruffleHog + gitleaks secondary | `push` / `pull_request` | Detect-only unless combined with layer 4 |
| 4 | **Enforcement** | Protected branch + required `secret-scan` status check | Merge to protected branch | Not bypassable without admin access |

All four are addressed by secrets-guard: layers 1-3 auto-installed;
layer 4 verified and documented (user must create the protection rule
once in GitHub UI or via `gh`).

## Architecture

### Repo layout

```
secrets-guard/
├── SKILL.md                            # Claude Code skill manifest
├── README.md
├── SECURITY.md
├── LICENSE                             # MIT
├── bin/secrets-guard                   # portable bash dispatcher (subcommand CLI)
├── lib/
│   ├── common.sh                       # logging, env, jq helpers
│   ├── install.sh                      # writes templates, wires hooks, hash-tracks changes
│   ├── uninstall.sh                    # reverses install with integrity checking
│   ├── scan.sh                         # one-shot history scan via gitleaks
│   ├── preflight.sh                    # checks tool availability + Bash version
│   └── check_branch_protection.sh      # gh-api based branch protection verifier
├── templates/
│   ├── pre-commit-config.yaml          # gitleaks pinned by tag
│   ├── gitleaks.toml                   # extends defaults + allowlist skeleton
│   ├── github-workflow.yml             # trufflehog --only-verified + optional unverified gitleaks job
│   └── claude-hook-block-secrets.sh    # PreToolUse hook script
├── rules/custom.toml                   # Anthropic keys, HF tokens, env-var patterns
├── schemas/                            # versioned JSON schemas for --json output
│   ├── install.v1.json
│   ├── scan.v1.json
│   ├── preflight.v1.json
│   ├── uninstall.v1.json
│   └── branch-protection.v1.json
├── references/
│   ├── installation.md
│   ├── threat_taxonomy.md
│   ├── tuning_playbook.md
│   └── branch_protection.md            # GitHub + gh CLI setup instructions
└── tests/
    ├── helpers.sh
    └── run_tests.sh
```

### CLI surface

```bash
bin/secrets-guard install <target-repo>                    # wire all 3 auto-installable layers
  --no-ci                                                  # skip GitHub Actions workflow
  --no-agent-hook                                          # skip Claude PreToolUse hook
  --force                                                  # overwrite conflicting files
  --post-install-scan                                      # run history scan after install, surface findings
  --scanner-bypass-mode={warn|block}                       # if existing config detected, warn vs block
bin/secrets-guard scan <target-repo>                       # one-shot history scan (standalone)
bin/secrets-guard preflight                                # host tool + Bash version check
bin/secrets-guard uninstall <target-repo>                  # reverse install
  --force                                                  # delete user-modified files we installed
bin/secrets-guard check-branch-protection <owner>/<repo>   # verify GitHub branch protection rules
  --branch=main                                            # branch to check (default: repo default)
bin/secrets-guard [--json] <command> ...                   # machine-readable output
```

### Exit codes (granular)

| Code | Meaning | Emitted by |
|------|---------|------------|
| `0` | Success / clean | All commands |
| `1` | Misuse (bad args, not a git repo) | All commands |
| `2` | Required dependency missing | preflight, install, scan |
| `3` | Findings — secrets detected | scan |
| `4` | Conflict — existing file would be overwritten without `--force` | install, uninstall |
| `5` | Policy violation — branch protection missing / misconfigured | check-branch-protection |
| `10` | Unexpected tool-internal error | All commands |

JSON error codes (in `--json` output) mirror these with descriptive
strings: `"ok"`, `"misuse"`, `"dep_missing"`, `"findings"`, `"conflict"`,
`"policy_violation"`, `"internal_error"`.

### JSON schema (per-command, v1)

Each command's `--json` output validates against a JSON Schema in
`schemas/<command>.v1.json`. Fields common to all responses:

```json
{
  "schema_version": 1,
  "command": "install",
  "status": "ok",
  "exit_code": 0,
  "timestamp": "2026-04-05T12:00:00Z",
  "data": { /* command-specific */ },
  "warnings": ["..."],
  "errors": []
}
```

Command-specific `data` shapes:
- **install**: `{ target, files_created, files_skipped, files_conflicted, settings_merged, manifest_path }`
- **scan**: `{ target, findings: [{rule_id, file, line, commit, description}], total }`
- **preflight**: `{ required: {tool: {present, version}}, optional: {...}, bash_version, missing_required }`
- **uninstall**: `{ target, files_removed, files_skipped_modified, settings_restored, manifest_found }`
- **check-branch-protection**: `{ owner, repo, branch, protected, required_checks, has_secret_scan_check, bypass_enabled, status }`

Schemas are versioned; `schema_version` field lets consumers detect
breaking changes. v2 schemas will ship alongside v1 until a deprecation
period ends.

## Templates written into target repos

### `.pre-commit-config.yaml` (layer 2)
Wraps gitleaks via the `pre-commit` framework. **gitleaks rev pinned to
`v8.21.2`** (specific tag, not `latest`). After copying, installer runs
`pre-commit install` inside target.

### `.gitleaks.toml` (layer 2 config)
Extends gitleaks defaults plus our custom rules. Allowlist skeleton:

```toml
[allowlist]
paths = [
  '''(?i)tests?/fixtures/.*''',
  '''.*\.example$''', '''.*\.sample$''',
  '''\.gitleaks\.toml''',
  '''\.secrets-guard-custom-rules\.toml''',
  '''\.secrets-guard-manifest''',
]
# Tight, anchored patterns — see "Detection rules" below
regexes = [
  '''\byour-key-here\b''',
  '''\bEXAMPLE_KEY\b''',
  '''\bdummy-(test|example|placeholder)-[a-z]+-key\b''',
  '''\bxxxxxxxxxxxx[a-zA-Z0-9]{0,20}\b''',
  '''["'=]replace[-_]me["'=]''',
]
```

### `.github/workflows/secret-scan.yml` (layer 3)
Two jobs in parallel:

1. **trufflehog-verified** (`--only-verified`) — high-confidence: any
   finding is a live credential requiring rotation.
2. **gitleaks-all** — broader coverage of unverified patterns (catches
   secrets for services trufflehog doesn't support, or offline-format
   credentials like private keys).

Both pinned to specific release tags (not `@main`) for reproducibility.
PR comment on findings is out of scope for v1 (add in v1.1).

### `.claude/hooks/block-secrets.sh` + `.claude/settings.json` merge

**Merge algorithm** (jq-based, deterministic):

```jq
# Input: existing .claude/settings.json (or {})
# Output: same structure, with exactly one of our PreToolUse entries

.hooks //= {}
| .hooks.PreToolUse //= []
# Remove any prior entry whose hooks[].command references our script
| .hooks.PreToolUse |= map(
    select((.hooks // []) | all(.command | test("block-secrets\\.sh") | not))
  )
# Append our entry with a matcher-based key for idempotency
| .hooks.PreToolUse += [{
    "matcher": "Edit|Write",
    "hooks": [{
      "type": "command",
      "command": ".claude/hooks/block-secrets.sh",
      "timeout": 10
    }]
  }]
```

**Conflict policy for existing settings.json:**
- File exists, no prior block-secrets.sh entry → **merge** (always safe,
  preserves other hooks).
- File exists, prior block-secrets.sh entry present → **replace** that
  entry (idempotent).
- File exists, malformed JSON → **abort with exit 4**, report line/col,
  suggest `--force` to back up & replace.
- File doesn't exist → **create** with minimal structure.

**Before touching settings.json, installer saves backup
`.claude/settings.json.sg-backup`** (only if target file exists AND no
backup already present). Manifest records the pre-merge SHA-256 hash
so uninstall can verify no user edits happened after install.

## Per-file conflict policy (install)

| Target file exists? | Matches our template? | `--force`? | Action |
|---|---|---|---|
| No | — | — | Write |
| Yes | Yes (content-identical) | — | Skip silently (idempotent) |
| Yes | No (user customized) | No | **Warn, skip file**, record in `files_conflicted` |
| Yes | No | Yes | **Back up to `<file>.sg-backup-<timestamp>`, overwrite**, record in `files_overwritten` |

Files always content-checked: `.pre-commit-config.yaml`,
`.gitleaks.toml`, `.secrets-guard-custom-rules.toml`,
`.github/workflows/secret-scan.yml`, `.claude/hooks/block-secrets.sh`.
`.claude/settings.json` uses the merge algorithm above, not this table.

## Manifest strategy (hash-based integrity)

Manifest file: `.secrets-guard-manifest` at target root.

**Format** (tab-separated, one record per line):
```
# secrets-guard manifest v2 — generated 2026-04-05T12:00:00Z
RECORD_TYPE<TAB>PATH<TAB>POST_INSTALL_SHA256<TAB>PRE_EXISTING_SHA256<TAB>EXTRA
```

Record types:
- `CREATED`: we wrote this file. `PRE_EXISTING_SHA256` = `-`.
- `MERGED`: we ran jq merge on existing JSON. `PRE_EXISTING_SHA256` = hash
  before merge. Backup path in `EXTRA`.
- `SKIPPED`: target existed with user content; we did not touch it.
  Recorded for completeness.

**Uninstall integrity check:** before deleting/restoring, compute current
file hash. If current hash ≠ `POST_INSTALL_SHA256`, file has been
user-edited since install. Behavior:
- Default: **skip the file**, record in `files_skipped_modified`, exit 0 with warning.
- `--force`: delete/restore anyway.

This closes the brittleness gap the review flagged: uninstall never
wipes files a user customized after install (unless they pass `--force`).

## Detection rules & allowlist strategy (tightened)

### Custom rules (`rules/custom.toml`)

Rules use **anchored regexes with keyword prefixes** to reduce FPs:

```toml
[[rules]]
id = "anthropic-api-key"
description = "Anthropic API key"
regex = '''sk-ant-api03-[A-Za-z0-9_-]{85,}'''     # anchor exact prefix pattern
keywords = ["sk-ant-"]

[[rules]]
id = "huggingface-token"
description = "Hugging Face access token"
regex = '''hf_[A-Za-z0-9]{34}'''                   # fixed length, not open-ended
keywords = ["hf_"]

[[rules]]
id = "env-var-anthropic"
description = "ANTHROPIC_API_KEY env var assignment"
regex = '''(?i)ANTHROPIC_API_KEY\s*[:=]\s*['"]?(sk-ant-[A-Za-z0-9_-]{50,})'''
keywords = ["ANTHROPIC_API_KEY"]
```

**Anchoring rule:** prefer provider-specific prefixes over generic
patterns. Avoid broad env-var captures that match any assignment —
those need secondary entropy checks which gitleaks defaults handle.

### Allowlist design principles

- **Never use unbounded wildcards in regexes.** `dummy-*-key` gets
  replaced with `dummy-(test|example|placeholder)-[a-z]+-key`.
- **Anchor with word boundaries** (`\b...\b`) where possible.
- **Prefer paths over regexes.** Path allowlists are explicit;
  regex allowlists can cause silent false negatives.
- **Document every entry.** Each allowlist line gets a comment
  explaining why it's safe.

## Safety properties

- **No target code execution.** Installer never runs `pip install`,
  `npm install`, `make`, or scripts from target repo.
- **Idempotent.** Hash-verified skips, jq-based settings merge, no
  duplicate hook entries.
- **Integrity-checked uninstall.** Refuses to delete/restore
  user-edited files without `--force`.
- **No network calls** on install except `pre-commit install` pulling
  its pinned hook repo.
- **Backups before destructive operations.** `.claude/settings.json`
  always backed up before merge.
- **Supports audit.** Manifest records before/after hashes for every
  touched file.

## Testing strategy

Regression suite in `tests/run_tests.sh`, each test creates a fresh
temp target repo:

### Install
1. Install into clean repo → expected files present, hook wired.
2. Install into repo with pre-existing `.pre-commit-config.yaml` → skip, warn, record conflict.
3. Install with `--force` overrides existing file → backup + overwrite.
4. Install into repo with pre-existing `.claude/settings.json` containing unrelated hooks → merge preserves other hooks.
5. Re-run install → idempotent, no duplicate hook entries, hashes unchanged.
6. Install + `--no-ci --no-agent-hook` → only layer 2 installed.

### Commit-time behavior (end-to-end)
7. Install + commit planted secret → blocked, exit 2.
8. Install + commit clean content → allowed, exit 0.
9. Install + **commit with `--no-verify`** → **succeeds** (documents the
   bypass exists). Test asserts this and the README/threat taxonomy
   call it out.
10. Install + commit allowlisted secret → allowed.

### Agent-time behavior
11. Claude hook blocks on stdin with secret → exit 2.
12. Claude hook passes clean stdin → exit 0.
13. Claude hook fail-open when gitleaks missing → exit 0 + loud warning.
14. Claude hook skips non-Edit/Write tools → exit 0.

### Scan
15. Scan finds historical planted secret → exit 3.
16. Scan on clean repo → exit 0.
17. Scan with `--json` → valid JSON matching `scan.v1.json` schema.

### Preflight
18. Preflight when tools missing → exit 2, names missing tools.
19. Preflight detects Bash < 4 → exit 1, clear error.

### Uninstall
20. Uninstall after clean install → all files removed, manifest consumed.
21. Uninstall restores pre-merge `.claude/settings.json` from backup.
22. Uninstall of user-edited file → **skipped, warn**, exit 0.
23. Uninstall with `--force` of user-edited file → deleted anyway.
24. Uninstall after manual edit of `.gitleaks.toml` → skipped by default.

### Branch protection
25. check-branch-protection against public `facebook/react`-type repo → runs, emits structured output. (Fixture: mock via `gh api` or HTTP stub.)

### JSON output
26. Each command with `--json` validates against its schema.

Tests run with real `gitleaks`/`pre-commit` when available; SKIP with
clear message otherwise. CI pins tool versions.

## Distribution & installation

**Convention**: git-clone + bash dispatcher (matches `repo-safety-scan`,
matches gitleaks/trufflehog's own distribution).

**Why not npm/npx**: tool wraps Go binaries and a Python package; no
native JS ecosystem to lean into.

**Why not pipx (v1)**: gitleaks itself isn't installable via pipx;
pipx would package only half the tool.

**User's one-time setup:**
```bash
git clone https://github.com/Anandsharma1/secrets-guard.git ~/.claude/skills/secrets-guard
# Optionally symlink to PATH
ln -s ~/.claude/skills/secrets-guard/bin/secrets-guard ~/.local/bin/secrets-guard
```

**Alternative install locations**: any path works. The dispatcher uses
`readlink -f` to resolve its own root, so `~/.claude/skills/`,
`~/tools/`, or a checked-in submodule all function identically.

**Future packaging** (v1.1+): Homebrew tap, shell-installable via
`curl … | bash`, Claude Code plugin marketplace entry once stable.

## Open questions / future work (deferred)

- **Baseline mode (v2)** — `.secrets.baseline` for onboarding noisy repos.
- **`secrets-guard upgrade <target>`** — bump pinned scanner versions.
- **PR comments on findings** — TruffleHog action can comment on PRs; add in v1.1.
- **Codex-specific hook** — revisit when Codex's hook API stabilizes.
- **Containerized test matrix** — deterministic CI across scanner versions.
- **Claude plugin-marketplace entry** — as alternative to git-clone.
- **Auto-configure branch protection** — requires PAT with admin scope; not v1.

## Decisions log

| # | Decision | Reason |
|---|----------|--------|
| 1 | Standalone repo (not nested in repo-safety-scan) | Different job: prevent vs audit. Independent lifecycle. |
| 2 | gitleaks for commit-time | Fast, offline, 150+ rules, active 2026 maintenance. |
| 3 | trufflehog `--only-verified` + gitleaks parallel job in CI | Verified = near-zero FP but limited coverage; gitleaks catches unverified patterns. Both together. |
| 4 | `PreToolUse` on Edit\|Write for Claude layer | PreCommit proposal closed by Anthropic; PreToolUse is the supported path. |
| 5 | git-clone distribution | Matches repo-safety-scan + underlying tools. |
| 6 | Skip Codex-specific hook in v1 | Codex commits trip git pre-commit (same layer). |
| 7 | Fail-open Claude hook when gitleaks missing, with loud warning | UX + the git hook is the real gate. Warning flagged at install & scan output. |
| 8 | No `.secrets.baseline` in v1 | Scope control. |
| 9 | jq-based merge for `.claude/settings.json` with backup | Preserves user hooks, idempotent, reversible. |
| 10 | All layers on by default; `--no-*` flags opt out | Secure default; user opts down. |
| **11** | **Guardrail/enforcement language distinction** | Review feedback: git hooks bypassable, only CI + branch protection enforces. Be honest in docs. |
| **12** | **Manifest v2 with hash-based integrity** | Review feedback: v1 manifest didn't handle user edits post-install. v2 hashes every touched file. |
| **13** | **Check-branch-protection command, not auto-configure** | Auto-setting branch protection needs `admin:repo` PAT scope. Too privileged for an install tool. |
| **14** | **Granular exit codes + JSON schema versioning** | Review feedback: coarse exit codes + schemaless JSON → fragile orchestration. |
| **15** | **Per-file conflict policy with backups** | Review feedback: "--force overwrites existing" was too coarse. |
| **16** | **Two parallel CI jobs (verified + gitleaks)** | Review feedback: `--only-verified` alone undersells coverage. |
| **17** | **Tightened allowlist patterns (anchored, narrow)** | Review feedback: broad allowlist = silent false negatives. |
| **18** | **Windows-native not supported v1** | WSL2 works. Focus on Linux + macOS. |
| **19** | **Bash ≥ 4.0 required** | macOS bash 3.x misses associative arrays + required features. |

## Revision notes

Revision 2 (2026-04-05) addresses an adversarial review that raised 12
concerns. Summary of changes:

1. **Security posture section added.** Distinguishes guardrails
   (bypassable) from enforcement (GitHub CI + branch protection).
2. **Branch protection elevated.** New `check-branch-protection`
   command + documented setup + `references/branch_protection.md`.
3. **Manifest v2** — hash-based integrity; uninstall respects user edits.
4. **`.claude/settings.json` merge algorithm** specified concretely (jq).
5. **Granular exit codes** (7 distinct codes) and **versioned JSON
   schemas** for every command.
6. **Platform matrix** added (Linux, macOS, WSL2; Bash ≥ 4.0).
7. **Per-file conflict policy** table specified.
8. **`--only-verified` tradeoff** honest + parallel gitleaks CI job added.
9. **Allowlist patterns tightened** (anchored, no unbounded wildcards).
10. **`--no-verify` bypass** tested explicitly + documented.
11. **Pinned scanner versions** in all templates.
12. **`--post-install-scan` flag** elevates the history scan from
    loose-future-work to first-class path.
