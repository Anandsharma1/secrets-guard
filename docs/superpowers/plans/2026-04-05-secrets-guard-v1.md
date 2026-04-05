# secrets-guard v1 Implementation Plan

> **NOTE:** This plan was written from the spec v1. The spec was subsequently
> revised to v2 after adversarial review. Deltas applied during implementation:
> - Manifest format → v2 (hash-based integrity; see spec § "Manifest strategy")
> - Granular exit codes (0,1,2,3,4,5,10); dispatcher defines them in `lib/common.sh`
> - Bash ≥ 4.0 check added to dispatcher + preflight
> - Per-file conflict policy (skip-unless-force + timestamped backup before overwrite)
> - Two parallel CI jobs (trufflehog verified + gitleaks unverified)
> - Tightened allowlist patterns (anchored, no unbounded wildcards)
> - `--post-install-scan` flag on install
> - `--no-verify` bypass test added to end-to-end tests (documents limitation)
> - New command: `check-branch-protection` (Task 13b)
> - New directory: `schemas/` with versioned JSON schemas (Task 13c)
> - New reference doc: `references/branch_protection.md` (Task 15)
> - Pinned versions: gitleaks v8.21.2, trufflehog v3.90.1

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `secrets-guard` — a git-clone-and-go tool that installs a 3-layer secret-protection stack (Claude `PreToolUse` hook + git `pre-commit` hook via gitleaks + GitHub Actions via trufflehog `--only-verified`) into any target git repo with one command.

**Architecture:** Shell dispatcher (`bin/secrets-guard`) routing subcommands (`install`, `uninstall`, `scan`, `preflight`) to library scripts in `lib/`. Templates live in `templates/` and get copied into target repos. Install tracks what it wrote via a `.secrets-guard-manifest` file in the target, so `uninstall` is a clean reverse. All features test-driven via a bash test harness in `tests/run_tests.sh` that dynamically creates temp target repos.

**Tech Stack:** Bash (dispatcher + lib + tests), `jq` (JSON manipulation of `.claude/settings.json`), `gitleaks` (commit-time scanning, stdin mode for Claude hook), `pre-commit` framework (wires git's native hook), `trufflehog` (CI via GitHub Actions). Python is not used in v1.

**Scope tightening vs. spec:** `lib/render_report.py` from the design doc is deferred to v2 — reports are small enough to render inline in shell. Everything else in the spec ships.

---

## File Structure

```
secrets-guard/
├── SKILL.md                             Task 14
├── README.md                            Task 14
├── SECURITY.md                          Task 14
├── LICENSE                              Task 1
├── .gitignore                           Task 1
├── bin/secrets-guard                    Task 5
├── lib/
│   ├── common.sh                        Task 3
│   ├── preflight.sh                     Task 4
│   ├── install.sh                       Tasks 8-11
│   ├── uninstall.sh                     Task 12
│   └── scan.sh                          Task 13
├── templates/
│   ├── pre-commit-config.yaml           Task 6
│   ├── gitleaks.toml                    Task 6
│   ├── github-workflow.yml              Task 6
│   └── claude-hook-block-secrets.sh     Task 7
├── rules/custom.toml                    Task 6
├── references/
│   ├── installation.md                  Task 15
│   ├── threat_taxonomy.md               Task 15
│   └── tuning_playbook.md               Task 15
└── tests/
    ├── helpers.sh                       Task 2
    └── run_tests.sh                     Task 2 + grows per feature
```

---

## Task 1: Repo scaffold (LICENSE, .gitignore, directory structure)

**Files:**
- Create: `LICENSE`, `.gitignore`
- Create directories: `bin/`, `lib/`, `templates/`, `rules/`, `references/`, `tests/`, `tests/fixtures/` (fixtures reserved for future static fixtures; dynamic fixtures are created at test time)

- [ ] **Step 1: Create directory skeleton**

```bash
cd /home/anand.sharma/Documents/Learning/Projects/AI/Security/secrets-guard
mkdir -p bin lib templates rules references tests/fixtures
```

- [ ] **Step 2: Write LICENSE (MIT, matching repo-safety-scan)**

Create `LICENSE`:
```
MIT License

Copyright (c) 2026 Anandsharma1

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

- [ ] **Step 3: Write .gitignore**

Create `.gitignore`:
```
# local scratch
*.log
/tmp/
/scratch/
.DS_Store

# test output
/tests/work/
```

- [ ] **Step 4: Commit**

```bash
git add LICENSE .gitignore
git commit -m "chore: scaffold LICENSE and .gitignore"
```

---

## Task 2: Test harness + helpers

**Files:**
- Create: `tests/run_tests.sh`, `tests/helpers.sh`

- [ ] **Step 1: Write tests/helpers.sh (fixture builders + assertions)**

Create `tests/helpers.sh`:
```bash
#!/usr/bin/env bash
# Shared test helpers. Sourced by run_tests.sh.

TESTS_RUN=0
TESTS_FAILED=0
CURRENT_TEST=""
WORK_ROOT=""

setup_work_root() {
  WORK_ROOT="$(mktemp -d -t secrets-guard-tests-XXXXXX)"
  export WORK_ROOT
}

cleanup_work_root() {
  [[ -n "$WORK_ROOT" && -d "$WORK_ROOT" ]] && rm -rf "$WORK_ROOT"
}

# Create a fresh target git repo and echo its path.
make_target_repo() {
  local name="${1:-target}"
  local dir="$WORK_ROOT/$name"
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" config user.name "Test User"
  git -C "$dir" config user.email "test@example.com"
  echo "# target" > "$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -q -m "initial"
  echo "$dir"
}

assert_file_exists() {
  if [[ ! -f "$1" ]]; then
    echo "  FAIL: expected file to exist: $1" >&2
    return 1
  fi
}

assert_file_absent() {
  if [[ -f "$1" ]]; then
    echo "  FAIL: expected file absent: $1" >&2
    return 1
  fi
}

assert_eq() {
  if [[ "$1" != "$2" ]]; then
    echo "  FAIL: expected '$2', got '$1'" >&2
    return 1
  fi
}

assert_contains() {
  if ! grep -qF -- "$2" "$1"; then
    echo "  FAIL: expected file '$1' to contain: $2" >&2
    return 1
  fi
}

assert_exit_code() {
  if [[ "$1" != "$2" ]]; then
    echo "  FAIL: expected exit code $2, got $1" >&2
    return 1
  fi
}

run_test() {
  local fn="$1"
  CURRENT_TEST="$fn"
  TESTS_RUN=$((TESTS_RUN + 1))
  echo "TEST: $fn"
  if ( set -e; "$fn" ); then
    echo "  ok"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    echo "  FAIL"
  fi
}

report_results() {
  echo
  echo "Ran $TESTS_RUN tests, $TESTS_FAILED failed."
  [[ "$TESTS_FAILED" -eq 0 ]]
}
```

- [ ] **Step 2: Write tests/run_tests.sh (skeleton + smoke test)**

Create `tests/run_tests.sh`:
```bash
#!/usr/bin/env bash
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/helpers.sh"

export SG_ROOT="$ROOT"
SG_BIN="$ROOT/bin/secrets-guard"

setup_work_root
trap cleanup_work_root EXIT

# --- smoke test: harness works ---
test_harness_smoke() {
  local target
  target="$(make_target_repo smoke)"
  assert_file_exists "$target/README.md"
  assert_file_exists "$target/.git/config"
}

# --- register tests ---
run_test test_harness_smoke

# (more tests appended per task)

report_results
```

- [ ] **Step 3: Make runnable, run it, verify it passes**

```bash
chmod +x tests/run_tests.sh
bash tests/run_tests.sh
```
Expected output:
```
TEST: test_harness_smoke
  ok

Ran 1 tests, 0 failed.
```

- [ ] **Step 4: Commit**

```bash
git add tests/
git commit -m "test: add test harness and helpers"
```

---

## Task 3: lib/common.sh (shared utilities)

**Files:**
- Create: `lib/common.sh`

- [ ] **Step 1: Write lib/common.sh**

Create `lib/common.sh`:
```bash
#!/usr/bin/env bash
# Shared utilities for secrets-guard library scripts.
# Sourced, not executed.

# Colors (disabled if not a TTY)
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_RED=$'\033[31m'; C_YELLOW=$'\033[33m'; C_GREEN=$'\033[32m'; C_DIM=$'\033[2m'; C_RESET=$'\033[0m'
else
  C_RED=""; C_YELLOW=""; C_GREEN=""; C_DIM=""; C_RESET=""
fi

log_info()  { echo "${C_DIM}[secrets-guard]${C_RESET} $*"; }
log_warn()  { echo "${C_YELLOW}[secrets-guard WARN]${C_RESET} $*" >&2; }
log_err()   { echo "${C_RED}[secrets-guard ERROR]${C_RESET} $*" >&2; }
log_ok()    { echo "${C_GREEN}[secrets-guard]${C_RESET} $*"; }

die() { log_err "$*"; exit 1; }

# Resolve SG_ROOT if not already exported (supports running lib/*.sh directly).
if [[ -z "${SG_ROOT:-}" ]]; then
  SG_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
: "${SG_TEMPLATES:=$SG_ROOT/templates}"
: "${SG_RULES:=$SG_ROOT/rules}"
: "${SG_JSON:=0}"
export SG_ROOT SG_TEMPLATES SG_RULES SG_JSON

# Require commands; exit non-zero if any missing.
require_cmd() {
  local missing=()
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    die "missing required tools: ${missing[*]}"
  fi
}

# Check that a directory is the root of a git working tree.
assert_git_repo() {
  local dir="$1"
  [[ -d "$dir" ]] || die "not a directory: $dir"
  git -C "$dir" rev-parse --show-toplevel >/dev/null 2>&1 || die "not a git repo: $dir"
  local top; top="$(git -C "$dir" rev-parse --show-toplevel)"
  [[ "$(cd "$dir" && pwd)" == "$top" ]] || die "path is inside a git repo but not its root: $dir (root is $top)"
}
```

- [ ] **Step 2: Commit**

```bash
git add lib/common.sh
git commit -m "feat: add lib/common.sh with logging and shared helpers"
```

---

## Task 4: lib/preflight.sh (check tool availability)

**Files:**
- Create: `lib/preflight.sh`
- Modify: `tests/run_tests.sh` (add preflight tests)

- [ ] **Step 1: Write failing test**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- preflight ---
test_preflight_reports_status() {
  local out
  out="$(bash "$ROOT/lib/preflight.sh" 2>&1)" || true
  echo "$out" | grep -q "git:" || { echo "  FAIL: no git line in output"; echo "$out"; return 1; }
  echo "$out" | grep -q "jq:" || { echo "  FAIL: no jq line"; return 1; }
  echo "$out" | grep -q "gitleaks:" || { echo "  FAIL: no gitleaks line"; return 1; }
  echo "$out" | grep -q "pre-commit:" || { echo "  FAIL: no pre-commit line"; return 1; }
  echo "$out" | grep -q "trufflehog:" || { echo "  FAIL: no trufflehog line"; return 1; }
}
run_test test_preflight_reports_status
```

- [ ] **Step 2: Run test, verify it fails**

```bash
bash tests/run_tests.sh
```
Expected: `test_preflight_reports_status` FAILS (script doesn't exist yet).

- [ ] **Step 3: Implement lib/preflight.sh**

Create `lib/preflight.sh`:
```bash
#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

# Tool status check: required + optional. Exits 0 if all required present, 1 otherwise.
REQUIRED=(git jq)
OPTIONAL=(gitleaks pre-commit trufflehog)

check_tool() {
  local tool="$1" kind="$2"
  if command -v "$tool" >/dev/null 2>&1; then
    local ver
    ver="$("$tool" --version 2>&1 | head -n1 || echo unknown)"
    printf "%-15s ok    %s\n" "$tool:" "$ver"
    return 0
  else
    printf "%-15s %s\n" "$tool:" "MISSING ($kind)"
    return 1
  fi
}

echo "secrets-guard preflight"
echo "======================="
missing_required=0
for t in "${REQUIRED[@]}"; do
  check_tool "$t" required || missing_required=$((missing_required + 1))
done
for t in "${OPTIONAL[@]}"; do
  check_tool "$t" optional || true
done

echo
if [[ "$missing_required" -gt 0 ]]; then
  log_err "$missing_required required tool(s) missing. See references/installation.md."
  exit 1
fi
log_ok "all required tools present"
exit 0
```

- [ ] **Step 4: Run test, verify it passes**

```bash
chmod +x lib/preflight.sh
bash tests/run_tests.sh
```
Expected: both tests pass.

- [ ] **Step 5: Commit**

```bash
git add lib/preflight.sh tests/run_tests.sh
git commit -m "feat: add preflight command with tool status report"
```

---

## Task 5: bin/secrets-guard dispatcher

**Files:**
- Create: `bin/secrets-guard`
- Modify: `tests/run_tests.sh` (add dispatcher tests)

- [ ] **Step 1: Write failing tests**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- dispatcher ---
test_dispatcher_help() {
  "$SG_BIN" --help >/dev/null 2>&1
  assert_exit_code $? 0
}

test_dispatcher_routes_preflight() {
  local out
  out="$("$SG_BIN" preflight 2>&1)" || true
  echo "$out" | grep -q "secrets-guard preflight" || { echo "  FAIL: preflight not routed"; return 1; }
}

test_dispatcher_unknown_command_exits_1() {
  "$SG_BIN" bogus >/dev/null 2>&1
  assert_exit_code $? 1
}
run_test test_dispatcher_help
run_test test_dispatcher_routes_preflight
run_test test_dispatcher_unknown_command_exits_1
```

- [ ] **Step 2: Run tests, verify they fail**

```bash
bash tests/run_tests.sh
```
Expected: dispatcher tests FAIL (binary doesn't exist yet).

- [ ] **Step 3: Write bin/secrets-guard**

Create `bin/secrets-guard`:
```bash
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "${BASH_SOURCE[0]}")"
SG_ROOT="$(cd "$(dirname "$SCRIPT_PATH")/.." && pwd)"
export SG_ROOT
export SG_LIB="$SG_ROOT/lib"
export SG_TEMPLATES="$SG_ROOT/templates"
export SG_RULES="$SG_ROOT/rules"

usage() {
  cat <<'EOF'
secrets-guard — install defense-in-depth secret protection into any git repo

USAGE:
  secrets-guard [--json] <command> [args...]

COMMANDS:
  install <target-repo>        Install all 3 layers into target repo
     --no-ci                   Skip GitHub Actions workflow
     --no-agent-hook           Skip Claude Code PreToolUse hook
     --force                   Overwrite existing config files
  uninstall <target-repo>      Reverse what install wrote
  scan <target-repo>           One-shot history scan via gitleaks
  preflight                    Check tool availability on this host
  help, --help, -h             Show this message

GLOBAL FLAGS:
  --json                       Emit machine-readable JSON where supported

Docs: https://github.com/Anandsharma1/secrets-guard
EOF
}

# Global flag parsing
SG_JSON=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --json) SG_JSON=1; shift ;;
    -h|--help|help) usage; exit 0 ;;
    -*) echo "Unknown global flag: $1" >&2; usage >&2; exit 1 ;;
    *) break ;;
  esac
done
export SG_JSON

cmd="${1:-}"
if [[ -z "$cmd" ]]; then usage; exit 0; fi
shift

case "$cmd" in
  install)   exec bash "$SG_LIB/install.sh" "$@" ;;
  uninstall) exec bash "$SG_LIB/uninstall.sh" "$@" ;;
  scan)      exec bash "$SG_LIB/scan.sh" "$@" ;;
  preflight) exec bash "$SG_LIB/preflight.sh" "$@" ;;
  *) echo "Unknown command: $cmd" >&2; usage >&2; exit 1 ;;
esac
```

- [ ] **Step 4: Make executable, run tests**

```bash
chmod +x bin/secrets-guard
bash tests/run_tests.sh
```
Expected: all tests pass.

- [ ] **Step 5: Commit**

```bash
git add bin/secrets-guard tests/run_tests.sh
git commit -m "feat: add CLI dispatcher routing to lib subcommands"
```

---

## Task 6: Static templates + custom rules

**Files:**
- Create: `templates/pre-commit-config.yaml`, `templates/gitleaks.toml`, `templates/github-workflow.yml`, `rules/custom.toml`

- [ ] **Step 1: Write templates/pre-commit-config.yaml**

Create `templates/pre-commit-config.yaml`:
```yaml
# Installed by secrets-guard. Extend freely.
repos:
  - repo: https://github.com/gitleaks/gitleaks
    rev: v8.21.2
    hooks:
      - id: gitleaks
```

- [ ] **Step 2: Write rules/custom.toml (patterns not in gitleaks defaults)**

Create `rules/custom.toml`:
```toml
# Custom gitleaks rules shipped with secrets-guard.
# Rules are additive on top of gitleaks' built-in ruleset.

[[rules]]
id = "anthropic-api-key"
description = "Anthropic API key"
regex = '''sk-ant-[A-Za-z0-9_-]{80,}'''
keywords = ["sk-ant-"]

[[rules]]
id = "huggingface-token"
description = "Hugging Face access token"
regex = '''hf_[A-Za-z0-9]{34,}'''
keywords = ["hf_"]

[[rules]]
id = "generic-anthropic-env-var"
description = "ANTHROPIC_API_KEY env var with non-placeholder value"
regex = '''(?i)anthropic[_-]?api[_-]?key['"]?\s*[:=]\s*['"]?([A-Za-z0-9_-]{30,})['"]?'''
keywords = ["anthropic_api_key", "ANTHROPIC_API_KEY"]

[[rules]]
id = "generic-openai-env-var"
description = "OPENAI_API_KEY env var with non-placeholder value"
regex = '''(?i)openai[_-]?api[_-]?key['"]?\s*[:=]\s*['"]?(sk-[A-Za-z0-9]{30,})['"]?'''
keywords = ["openai_api_key", "OPENAI_API_KEY"]

[[rules]]
id = "azure-openai-endpoint-key"
description = "Azure OpenAI endpoint key"
regex = '''(?i)(azure[_-]?openai[_-]?key|AZURE_OPENAI_KEY)['"]?\s*[:=]\s*['"]?([a-f0-9]{32,})['"]?'''
keywords = ["azure_openai_key", "AZURE_OPENAI_KEY"]
```

- [ ] **Step 3: Write templates/gitleaks.toml (extends defaults + our rules + allowlist)**

Create `templates/gitleaks.toml`:
```toml
# secrets-guard default config. Edit freely to tune per-repo.
# Docs: https://github.com/gitleaks/gitleaks#configuration

title = "secrets-guard gitleaks config"

[extend]
useDefault = true
# Custom rules ship with secrets-guard; installer copies rules/custom.toml
# next to this file as .secrets-guard-custom-rules.toml.
path = ".secrets-guard-custom-rules.toml"

[allowlist]
description = "secrets-guard allowlist — known-safe paths and dummy values"
paths = [
  '''(?i)tests?/fixtures/.*''',
  '''.*\.example$''',
  '''.*\.sample$''',
  '''\.gitleaks\.toml''',
  '''\.secrets-guard-custom-rules\.toml''',
  '''\.secrets-guard-manifest''',
]
regexes = [
  '''your-key-here''',
  '''EXAMPLE_KEY''',
  '''dummy-[A-Za-z0-9-]+-key''',
  '''xxxxxxxxxxxx''',
  '''(?i)placeholder''',
]
# To exempt historical findings, add commit hashes here:
# commits = ["abc123..."]
```

- [ ] **Step 4: Write templates/github-workflow.yml**

Create `templates/github-workflow.yml`:
```yaml
# Installed by secrets-guard. Runs TruffleHog --only-verified on every
# push and PR. A finding here is a real live credential — rotate it.
name: secret-scan

on:
  push:
  pull_request:

jobs:
  trufflehog:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - name: TruffleHog
        uses: trufflesecurity/trufflehog@main
        with:
          extra_args: --only-verified
```

- [ ] **Step 5: Commit**

```bash
git add templates/ rules/
git commit -m "feat: add static templates (pre-commit, gitleaks, workflow) and custom rules"
```

---

## Task 7: Claude hook template with unit test

**Files:**
- Create: `templates/claude-hook-block-secrets.sh`
- Modify: `tests/run_tests.sh` (add hook unit tests)

- [ ] **Step 1: Write failing tests**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- claude hook template ---
test_hook_blocks_on_anthropic_key_stdin() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks not installed"; return 0; fi
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo hook_block)"
  cp "$ROOT/templates/gitleaks.toml" "$target/.gitleaks.toml"
  cp "$ROOT/rules/custom.toml" "$target/.secrets-guard-custom-rules.toml"
  local payload='{"tool_name":"Write","tool_input":{"content":"ANTHROPIC_API_KEY=sk-ant-api03-'"$(printf '%.0sA' {1..90})"'"}}'
  CLAUDE_PROJECT_DIR="$target" echo "$payload" | bash "$hook" >/dev/null 2>&1
  assert_exit_code $? 2
}

test_hook_allows_clean_content() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks not installed"; return 0; fi
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo hook_allow)"
  cp "$ROOT/templates/gitleaks.toml" "$target/.gitleaks.toml"
  cp "$ROOT/rules/custom.toml" "$target/.secrets-guard-custom-rules.toml"
  local payload='{"tool_name":"Write","tool_input":{"content":"hello world\nno secrets here\n"}}'
  CLAUDE_PROJECT_DIR="$target" echo "$payload" | bash "$hook" >/dev/null 2>&1
  assert_exit_code $? 0
}

test_hook_fail_open_when_gitleaks_absent() {
  # Simulate gitleaks-missing via PATH scrub
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo hook_absent)"
  local payload='{"tool_name":"Write","tool_input":{"content":"anything"}}'
  CLAUDE_PROJECT_DIR="$target" PATH="/nonexistent" /bin/bash -c "echo '$payload' | bash '$hook'" >/dev/null 2>&1
  assert_exit_code $? 0
}

test_hook_skips_non_write_tools() {
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo hook_skip)"
  local payload='{"tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}'
  CLAUDE_PROJECT_DIR="$target" echo "$payload" | bash "$hook" >/dev/null 2>&1
  assert_exit_code $? 0
}
run_test test_hook_blocks_on_anthropic_key_stdin
run_test test_hook_allows_clean_content
run_test test_hook_fail_open_when_gitleaks_absent
run_test test_hook_skips_non_write_tools
```

- [ ] **Step 2: Run tests, verify they fail**

```bash
bash tests/run_tests.sh
```
Expected: hook tests FAIL (template doesn't exist).

- [ ] **Step 3: Write templates/claude-hook-block-secrets.sh**

Create `templates/claude-hook-block-secrets.sh`:
```bash
#!/usr/bin/env bash
# Claude Code PreToolUse hook installed by secrets-guard.
# Blocks Edit|Write tool calls when gitleaks detects a secret in content.
# Fail-open if gitleaks is not installed — the git pre-commit hook is the real gate.
set -euo pipefail

# Require jq; if absent, fail-open (the git hook catches commits anyway)
command -v jq >/dev/null 2>&1 || exit 0
command -v gitleaks >/dev/null 2>&1 || exit 0

input="$(cat)"
tool="$(echo "$input" | jq -r '.tool_name // empty')"
[[ "$tool" == "Edit" || "$tool" == "Write" ]] || exit 0

content="$(echo "$input" | jq -r '.tool_input.content // .tool_input.new_string // empty')"
[[ -n "$content" ]] || exit 0

config_arg=""
if [[ -n "${CLAUDE_PROJECT_DIR:-}" && -f "$CLAUDE_PROJECT_DIR/.gitleaks.toml" ]]; then
  config_arg=(-c "$CLAUDE_PROJECT_DIR/.gitleaks.toml")
else
  config_arg=()
fi

if echo "$content" | gitleaks stdin --no-banner "${config_arg[@]}" >/dev/null 2>&1; then
  exit 0
else
  echo "BLOCKED by secrets-guard: gitleaks detected a secret in the content Claude was about to write." >&2
  echo "Remove the secret, or if this is a false positive, add an allowlist entry in .gitleaks.toml." >&2
  exit 2
fi
```

- [ ] **Step 4: Run tests, verify they pass**

```bash
chmod +x templates/claude-hook-block-secrets.sh
bash tests/run_tests.sh
```
Expected: all tests pass (or SKIP if gitleaks not installed locally — acceptable).

- [ ] **Step 5: Commit**

```bash
git add templates/claude-hook-block-secrets.sh tests/run_tests.sh
git commit -m "feat: add Claude PreToolUse hook template with stdin secret detection"
```

---

## Task 8: lib/install.sh core (validate target, copy base templates, wire pre-commit)

**Files:**
- Create: `lib/install.sh`
- Modify: `tests/run_tests.sh`

- [ ] **Step 1: Write failing test**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- install (core layer 2) ---
test_install_writes_gitleaks_and_precommit_configs() {
  local target; target="$(make_target_repo install_core)"
  "$SG_BIN" install "$target" >/dev/null 2>&1 || { echo "  FAIL: install exited non-zero"; return 1; }
  assert_file_exists "$target/.pre-commit-config.yaml"
  assert_file_exists "$target/.gitleaks.toml"
  assert_file_exists "$target/.secrets-guard-custom-rules.toml"
  assert_contains "$target/.pre-commit-config.yaml" "gitleaks"
}

test_install_rejects_non_git_target() {
  local target="$WORK_ROOT/not_a_repo"
  mkdir -p "$target"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  assert_exit_code $? 1
}

test_install_runs_pre_commit_install() {
  if ! command -v pre-commit >/dev/null; then echo "  SKIP: pre-commit not installed"; return 0; fi
  local target; target="$(make_target_repo install_precommit)"
  "$SG_BIN" install "$target" >/dev/null 2>&1 || { echo "  FAIL: install non-zero"; return 1; }
  assert_file_exists "$target/.git/hooks/pre-commit"
}
run_test test_install_writes_gitleaks_and_precommit_configs
run_test test_install_rejects_non_git_target
run_test test_install_runs_pre_commit_install
```

- [ ] **Step 2: Run tests, verify failure**

```bash
bash tests/run_tests.sh
```
Expected: install tests FAIL.

- [ ] **Step 3: Write lib/install.sh**

Create `lib/install.sh`:
```bash
#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

# Flags (Task 10 expands these)
FORCE=0
NO_CI=0
NO_AGENT_HOOK=0
TARGET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --force)          FORCE=1; shift ;;
    --no-ci)          NO_CI=1; shift ;;
    --no-agent-hook)  NO_AGENT_HOOK=1; shift ;;
    -h|--help)        echo "Usage: secrets-guard install <target> [--force] [--no-ci] [--no-agent-hook]"; exit 0 ;;
    -*)               die "unknown flag: $1" ;;
    *)
      if [[ -z "$TARGET" ]]; then TARGET="$1"; shift
      else die "unexpected arg: $1"; fi
      ;;
  esac
done

[[ -n "$TARGET" ]] || die "target repo path required"
TARGET="$(cd "$TARGET" && pwd)"
require_cmd git
assert_git_repo "$TARGET"

MANIFEST="$TARGET/.secrets-guard-manifest"

# copy_template SRC DST DESCRIPTION
copy_template() {
  local src="$1" dst="$2" desc="$3"
  local dst_dir; dst_dir="$(dirname "$dst")"
  mkdir -p "$dst_dir"
  if [[ -f "$dst" && "$FORCE" -eq 0 ]]; then
    if cmp -s "$src" "$dst"; then
      log_info "unchanged: $desc"
      return 0
    else
      log_warn "exists (skipping, use --force to overwrite): $desc"
      return 0
    fi
  fi
  cp "$src" "$dst"
  log_ok "wrote: $desc"
  echo "CREATED	$(realpath --relative-to="$TARGET" "$dst")" >> "$MANIFEST"
}

# Start manifest fresh each install run (we append to it as we go).
# Task 10 hardens this with a merge-with-existing-manifest strategy.
> "$MANIFEST"
echo "# secrets-guard manifest v1 — generated $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MANIFEST"

copy_template "$SG_TEMPLATES/pre-commit-config.yaml" "$TARGET/.pre-commit-config.yaml" ".pre-commit-config.yaml"
copy_template "$SG_TEMPLATES/gitleaks.toml" "$TARGET/.gitleaks.toml" ".gitleaks.toml"
copy_template "$SG_RULES/custom.toml" "$TARGET/.secrets-guard-custom-rules.toml" ".secrets-guard-custom-rules.toml"

# Wire git's native pre-commit hook
if command -v pre-commit >/dev/null 2>&1; then
  ( cd "$TARGET" && pre-commit install >/dev/null 2>&1 ) \
    && log_ok "git pre-commit hook wired" \
    || log_warn "pre-commit install failed"
else
  log_warn "pre-commit not installed — skipping hook wiring. Install and run 'pre-commit install' in target repo."
fi

log_ok "install complete: $TARGET"
log_info "manifest: $MANIFEST"
```

- [ ] **Step 4: Run tests, verify pass**

```bash
chmod +x lib/install.sh
bash tests/run_tests.sh
```
Expected: all pass (pre-commit test may SKIP if tool missing).

- [ ] **Step 5: Commit**

```bash
git add lib/install.sh tests/run_tests.sh
git commit -m "feat: install.sh writes layer-2 configs and wires pre-commit hook"
```

---

## Task 9: install.sh — Claude settings.json merge (layer 1) + workflow (layer 3)

**Files:**
- Modify: `lib/install.sh`
- Modify: `tests/run_tests.sh`

- [ ] **Step 1: Write failing tests**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- install layers 1 + 3 ---
test_install_writes_github_workflow() {
  local target; target="$(make_target_repo install_ci)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  assert_file_exists "$target/.github/workflows/secret-scan.yml"
  assert_contains "$target/.github/workflows/secret-scan.yml" "only-verified"
}

test_install_writes_claude_hook_script() {
  local target; target="$(make_target_repo install_hook)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  assert_file_exists "$target/.claude/hooks/block-secrets.sh"
  [[ -x "$target/.claude/hooks/block-secrets.sh" ]] || { echo "  FAIL: hook not executable"; return 1; }
}

test_install_creates_claude_settings_when_missing() {
  local target; target="$(make_target_repo install_settings_new)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  assert_file_exists "$target/.claude/settings.json"
  jq -e '.hooks.PreToolUse[0].hooks[0].command | test("block-secrets.sh")' "$target/.claude/settings.json" >/dev/null || {
    echo "  FAIL: settings.json missing our hook"; cat "$target/.claude/settings.json"; return 1; }
}

test_install_merges_into_existing_claude_settings() {
  local target; target="$(make_target_repo install_settings_merge)"
  mkdir -p "$target/.claude"
  cat > "$target/.claude/settings.json" <<'JSON'
{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"echo existing"}]}]}}
JSON
  "$SG_BIN" install "$target" >/dev/null 2>&1
  # Existing Stop hook preserved
  jq -e '.hooks.Stop[0].hooks[0].command == "echo existing"' "$target/.claude/settings.json" >/dev/null || {
    echo "  FAIL: existing Stop hook lost"; cat "$target/.claude/settings.json"; return 1; }
  # Our PreToolUse hook present
  jq -e '.hooks.PreToolUse[] | select(.hooks[0].command | test("block-secrets.sh"))' "$target/.claude/settings.json" >/dev/null || {
    echo "  FAIL: our hook not merged"; return 1; }
}
run_test test_install_writes_github_workflow
run_test test_install_writes_claude_hook_script
run_test test_install_creates_claude_settings_when_missing
run_test test_install_merges_into_existing_claude_settings
```

- [ ] **Step 2: Run tests, verify failure**

```bash
bash tests/run_tests.sh
```

- [ ] **Step 3: Extend lib/install.sh**

Add to `lib/install.sh` just **before** the final `log_ok "install complete"` line:
```bash
# --- Layer 3: GitHub Actions workflow ---
if [[ "$NO_CI" -eq 0 ]]; then
  copy_template "$SG_TEMPLATES/github-workflow.yml" "$TARGET/.github/workflows/secret-scan.yml" ".github/workflows/secret-scan.yml"
else
  log_info "skipped: GitHub workflow (--no-ci)"
fi

# --- Layer 1: Claude Code PreToolUse hook ---
if [[ "$NO_AGENT_HOOK" -eq 0 ]]; then
  require_cmd jq
  copy_template "$SG_TEMPLATES/claude-hook-block-secrets.sh" "$TARGET/.claude/hooks/block-secrets.sh" ".claude/hooks/block-secrets.sh"
  chmod +x "$TARGET/.claude/hooks/block-secrets.sh"

  local_settings="$TARGET/.claude/settings.json"
  mkdir -p "$(dirname "$local_settings")"
  if [[ ! -f "$local_settings" ]]; then
    echo '{}' > "$local_settings"
    echo "CREATED	.claude/settings.json" >> "$MANIFEST"
  else
    # Track merge with pre-merge hash for safe uninstall
    pre_hash="$(sha256sum "$local_settings" | awk '{print $1}')"
    cp "$local_settings" "$local_settings.sg-backup"
    echo "MERGED	.claude/settings.json	$pre_hash" >> "$MANIFEST"
    echo "CREATED	.claude/settings.json.sg-backup" >> "$MANIFEST"
  fi

  # Idempotent jq merge: remove any prior block-secrets.sh entry then add ours
  tmp="$(mktemp)"
  jq '
    .hooks //= {} |
    .hooks.PreToolUse //= [] |
    .hooks.PreToolUse |= map(select((.hooks // []) | all(.command | test("block-secrets.sh") | not))) |
    .hooks.PreToolUse += [{"matcher":"Edit|Write","hooks":[{"type":"command","command":".claude/hooks/block-secrets.sh","timeout":10}]}]
  ' "$local_settings" > "$tmp" && mv "$tmp" "$local_settings"
  log_ok "Claude PreToolUse hook registered in .claude/settings.json"
else
  log_info "skipped: Claude agent hook (--no-agent-hook)"
fi
```

- [ ] **Step 4: Run tests, verify pass**

```bash
bash tests/run_tests.sh
```

- [ ] **Step 5: Commit**

```bash
git add lib/install.sh tests/run_tests.sh
git commit -m "feat: install.sh adds GitHub workflow and merges Claude settings.json"
```

---

## Task 10: install.sh — flags (--no-ci, --no-agent-hook, --force)

**Files:**
- Modify: `tests/run_tests.sh`

(Flag logic already added in Task 9; this task verifies behavior and locks it in with tests.)

- [ ] **Step 1: Write tests for flags**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- install flags ---
test_install_no_ci_omits_workflow() {
  local target; target="$(make_target_repo install_no_ci)"
  "$SG_BIN" install "$target" --no-ci >/dev/null 2>&1
  assert_file_absent "$target/.github/workflows/secret-scan.yml"
  assert_file_exists "$target/.gitleaks.toml"
}

test_install_no_agent_hook_omits_claude() {
  local target; target="$(make_target_repo install_no_agent)"
  "$SG_BIN" install "$target" --no-agent-hook >/dev/null 2>&1
  assert_file_absent "$target/.claude/hooks/block-secrets.sh"
  assert_file_exists "$target/.gitleaks.toml"
}

test_install_preserves_existing_gitleaks_config_without_force() {
  local target; target="$(make_target_repo install_preserve)"
  echo "# user custom" > "$target/.gitleaks.toml"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  assert_contains "$target/.gitleaks.toml" "user custom"
}

test_install_force_overwrites_existing() {
  local target; target="$(make_target_repo install_force)"
  echo "# user custom" > "$target/.gitleaks.toml"
  "$SG_BIN" install "$target" --force >/dev/null 2>&1
  grep -q "user custom" "$target/.gitleaks.toml" && { echo "  FAIL: --force did not overwrite"; return 1; }
  assert_contains "$target/.gitleaks.toml" "secrets-guard"
}
run_test test_install_no_ci_omits_workflow
run_test test_install_no_agent_hook_omits_claude
run_test test_install_preserves_existing_gitleaks_config_without_force
run_test test_install_force_overwrites_existing
```

- [ ] **Step 2: Run tests, verify pass**

```bash
bash tests/run_tests.sh
```
Expected: all pass (flags already implemented in Task 9).

- [ ] **Step 3: Commit**

```bash
git add tests/run_tests.sh
git commit -m "test: lock in install flag behavior (--no-ci, --no-agent-hook, --force)"
```

---

## Task 11: install.sh — idempotency + end-to-end commit-block test

**Files:**
- Modify: `tests/run_tests.sh`

- [ ] **Step 1: Write end-to-end test: install then try to commit a secret**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- end-to-end: install then commit secret should fail ---
test_install_blocks_commit_with_secret() {
  if ! command -v gitleaks >/dev/null || ! command -v pre-commit >/dev/null; then
    echo "  SKIP: gitleaks or pre-commit missing"; return 0
  fi
  local target; target="$(make_target_repo e2e_block)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  # Plant a real-shape Anthropic key (fake but matches pattern)
  echo "ANTHROPIC_API_KEY=sk-ant-api03-$(printf '%.0sA' {1..90})" > "$target/leak.txt"
  git -C "$target" add leak.txt
  ( cd "$target" && git commit -m "should fail" >/dev/null 2>&1 )
  local rc=$?
  [[ "$rc" -ne 0 ]] || { echo "  FAIL: commit succeeded but should have been blocked"; return 1; }
}

test_install_allows_commit_clean() {
  if ! command -v gitleaks >/dev/null || ! command -v pre-commit >/dev/null; then
    echo "  SKIP: gitleaks or pre-commit missing"; return 0
  fi
  local target; target="$(make_target_repo e2e_clean)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  echo "just a normal line" > "$target/clean.txt"
  git -C "$target" add clean.txt
  ( cd "$target" && git commit -m "clean commit" >/dev/null 2>&1 )
  local rc=$?
  assert_exit_code $rc 0
}

# --- idempotency: rerunning install is safe ---
test_install_idempotent_second_run() {
  local target; target="$(make_target_repo idempotent)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local first_hash; first_hash="$(sha256sum "$target/.gitleaks.toml" | awk '{print $1}')"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local second_hash; second_hash="$(sha256sum "$target/.gitleaks.toml" | awk '{print $1}')"
  assert_eq "$first_hash" "$second_hash"
  # settings.json should have exactly ONE of our hook entries, not two
  local count; count="$(jq '[.hooks.PreToolUse[]? | select(.hooks[].command | test("block-secrets.sh"))] | length' "$target/.claude/settings.json")"
  assert_eq "$count" "1"
}
run_test test_install_blocks_commit_with_secret
run_test test_install_allows_commit_clean
run_test test_install_idempotent_second_run
```

- [ ] **Step 2: Run tests**

```bash
bash tests/run_tests.sh
```
Expected: all pass (jq merge step in Task 9 already removes-then-adds, giving idempotency).

- [ ] **Step 3: Commit**

```bash
git add tests/run_tests.sh
git commit -m "test: end-to-end commit-block and install idempotency"
```

---

## Task 12: lib/uninstall.sh (reverse from manifest)

**Files:**
- Create: `lib/uninstall.sh`
- Modify: `tests/run_tests.sh`

- [ ] **Step 1: Write failing tests**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- uninstall ---
test_uninstall_removes_created_files() {
  local target; target="$(make_target_repo uninstall_created)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1 || { echo "  FAIL: uninstall exited non-zero"; return 1; }
  assert_file_absent "$target/.pre-commit-config.yaml"
  assert_file_absent "$target/.gitleaks.toml"
  assert_file_absent "$target/.secrets-guard-custom-rules.toml"
  assert_file_absent "$target/.github/workflows/secret-scan.yml"
  assert_file_absent "$target/.claude/hooks/block-secrets.sh"
  assert_file_absent "$target/.secrets-guard-manifest"
}

test_uninstall_restores_preexisting_settings_json() {
  local target; target="$(make_target_repo uninstall_restore)"
  mkdir -p "$target/.claude"
  cat > "$target/.claude/settings.json" <<'JSON'
{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"echo existing"}]}]}}
JSON
  local pre_hash; pre_hash="$(sha256sum "$target/.claude/settings.json" | awk '{print $1}')"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  local post_hash; post_hash="$(sha256sum "$target/.claude/settings.json" | awk '{print $1}')"
  assert_eq "$post_hash" "$pre_hash"
}

test_uninstall_deletes_settings_json_if_we_created_it() {
  local target; target="$(make_target_repo uninstall_delete_settings)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  assert_file_absent "$target/.claude/settings.json"
}
run_test test_uninstall_removes_created_files
run_test test_uninstall_restores_preexisting_settings_json
run_test test_uninstall_deletes_settings_json_if_we_created_it
```

- [ ] **Step 2: Run tests, verify failure**

```bash
bash tests/run_tests.sh
```

- [ ] **Step 3: Write lib/uninstall.sh**

Create `lib/uninstall.sh`:
```bash
#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

TARGET=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) echo "Usage: secrets-guard uninstall <target>"; exit 0 ;;
    -*) die "unknown flag: $1" ;;
    *) TARGET="$1"; shift ;;
  esac
done

[[ -n "$TARGET" ]] || die "target repo path required"
TARGET="$(cd "$TARGET" && pwd)"
assert_git_repo "$TARGET"

MANIFEST="$TARGET/.secrets-guard-manifest"
[[ -f "$MANIFEST" ]] || die "no manifest at $MANIFEST — nothing to uninstall"

# Process manifest in reverse (settings.json backup entries need restoring before manifest itself is removed)
# Separate CREATED and MERGED; restore MERGED first (to undo jq merges), then delete CREATED files.

# Restore any merged settings.json from backup
while IFS=$'\t' read -r kind path detail; do
  [[ "$kind" == "MERGED" ]] || continue
  backup="$TARGET/$path.sg-backup"
  if [[ -f "$backup" ]]; then
    mv "$backup" "$TARGET/$path"
    log_ok "restored: $path (from backup)"
  else
    log_warn "no backup for merged file: $path"
  fi
done < <(grep -v '^#' "$MANIFEST" | grep -v '^$')

# Delete CREATED files
while IFS=$'\t' read -r kind path detail; do
  [[ "$kind" == "CREATED" ]] || continue
  full="$TARGET/$path"
  # Skip backup files that restore step already handled
  if [[ "$path" == *.sg-backup && ! -f "$full" ]]; then continue; fi
  if [[ -f "$full" ]]; then
    rm -f "$full"
    log_ok "removed: $path"
  fi
done < <(grep -v '^#' "$MANIFEST" | grep -v '^$')

# Clean up empty directories we may have created
for d in .claude/hooks .claude .github/workflows .github; do
  full="$TARGET/$d"
  [[ -d "$full" ]] && rmdir "$full" 2>/dev/null && log_info "removed empty dir: $d"
done

rm -f "$MANIFEST"
log_ok "uninstall complete: $TARGET"
log_info "note: git's .git/hooks/pre-commit was left in place — run 'pre-commit uninstall' in target if desired"
```

- [ ] **Step 4: Run tests, verify pass**

```bash
chmod +x lib/uninstall.sh
bash tests/run_tests.sh
```

- [ ] **Step 5: Commit**

```bash
git add lib/uninstall.sh tests/run_tests.sh
git commit -m "feat: add uninstall.sh that reverses install from manifest"
```

---

## Task 13: lib/scan.sh (one-shot history scan)

**Files:**
- Create: `lib/scan.sh`
- Modify: `tests/run_tests.sh`

- [ ] **Step 1: Write failing tests**

Append to `tests/run_tests.sh` before `report_results`:
```bash
# --- scan ---
test_scan_finds_historical_secret() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local target; target="$(make_target_repo scan_history)"
  echo "ANTHROPIC_API_KEY=sk-ant-api03-$(printf '%.0sB' {1..90})" > "$target/leak.txt"
  git -C "$target" add leak.txt
  git -C "$target" -c user.name=t -c user.email=t@x commit -q --no-verify -m "leak"
  "$SG_BIN" scan "$target" >/dev/null 2>&1
  assert_exit_code $? 2
}

test_scan_clean_repo_exits_zero() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local target; target="$(make_target_repo scan_clean)"
  "$SG_BIN" scan "$target" >/dev/null 2>&1
  assert_exit_code $? 0
}
run_test test_scan_finds_historical_secret
run_test test_scan_clean_repo_exits_zero
```

- [ ] **Step 2: Run tests, verify failure**

```bash
bash tests/run_tests.sh
```

- [ ] **Step 3: Write lib/scan.sh**

Create `lib/scan.sh`:
```bash
#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

TARGET=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) echo "Usage: secrets-guard scan <target>"; exit 0 ;;
    -*) die "unknown flag: $1" ;;
    *) TARGET="$1"; shift ;;
  esac
done

[[ -n "$TARGET" ]] || die "target repo path required"
TARGET="$(cd "$TARGET" && pwd)"
assert_git_repo "$TARGET"
require_cmd git
command -v gitleaks >/dev/null 2>&1 || die "gitleaks not installed. See references/installation.md"

# Use target's own .gitleaks.toml if present, else our template
config_arg=(-c "$SG_TEMPLATES/gitleaks.toml")
if [[ -f "$TARGET/.gitleaks.toml" ]]; then
  config_arg=(-c "$TARGET/.gitleaks.toml")
fi

report_file="$(mktemp -t secrets-guard-scan-XXXXXX.json)"
trap 'rm -f "$report_file"' EXIT

set +e
gitleaks detect --source "$TARGET" "${config_arg[@]}" --report-format json --report-path "$report_file" --no-banner >/dev/null 2>&1
rc=$?
set -e

if [[ "$SG_JSON" -eq 1 ]]; then
  cat "$report_file"
else
  if [[ "$rc" -eq 0 ]]; then
    log_ok "scan clean: no findings in $TARGET"
  else
    n="$(jq 'length' "$report_file" 2>/dev/null || echo "?")"
    log_warn "scan found $n finding(s) in $TARGET"
    echo
    jq -r '.[] | "  - \(.RuleID) \(.File):\(.StartLine)  \(.Description)"' "$report_file" 2>/dev/null || cat "$report_file"
  fi
fi

# Pass through gitleaks exit code: 0 clean, 1 tool error, other = findings → map to 2
if [[ "$rc" -eq 0 ]]; then exit 0; fi
if [[ "$rc" -eq 1 ]]; then exit 1; fi
exit 2
```

- [ ] **Step 4: Run tests, verify pass**

```bash
chmod +x lib/scan.sh
bash tests/run_tests.sh
```

- [ ] **Step 5: Commit**

```bash
git add lib/scan.sh tests/run_tests.sh
git commit -m "feat: add scan.sh for one-shot history scan via gitleaks"
```

---

## Task 14: SKILL.md, README.md, SECURITY.md

**Files:**
- Create: `SKILL.md`, `README.md`, `SECURITY.md`

- [ ] **Step 1: Write SKILL.md**

Create `SKILL.md`:
```markdown
---
name: secrets-guard
description: Use when the user wants to install defense-in-depth secret-scanning protection into a git repo — blocks API keys, passwords, and tokens from being written by the agent, committed locally, or pushed to GitHub. Triggered by phrases like "install secrets-guard", "prevent secret commits", "add pre-commit secret scan", "set up gitleaks in this repo", "stop me from committing API keys".
---

# secrets-guard

Installs a 3-layer secret-protection stack into any git repo with one
command: Claude Code PreToolUse hook (agent-time) + git's native
pre-commit hook wired to gitleaks (commit-time) + GitHub Actions running
TruffleHog --only-verified (push-time).

## When to use

- User has a git repo and wants to prevent secrets from being committed.
- User is onboarding a new repo and wants defense-in-depth set up.
- User wants Claude Code to refuse to write secrets into files.

**Do not use** for scanning downloaded code for malware (that's
`repo-safety-scan`). secrets-guard is about protecting your *own* repos.

## Invocation

```bash
# Install all three layers
bin/secrets-guard install <target-repo>

# Selective install
bin/secrets-guard install <target> --no-ci --no-agent-hook

# One-shot history scan (no install)
bin/secrets-guard scan <target-repo>

# Check tool availability on this host
bin/secrets-guard preflight

# Reverse install
bin/secrets-guard uninstall <target-repo>
```

## How Claude should use this skill

1. **Confirm target.** Ask which repo to install into. Confirm it's a
   git working-tree root.
2. **Run preflight first.** Execute `bin/secrets-guard preflight` via
   Bash and surface any missing required tools (`git`, `jq`). Warn
   about missing optional tools (`gitleaks`, `pre-commit`, `trufflehog`)
   with install hints from `references/installation.md`.
3. **Run install.** Execute `bin/secrets-guard install <target>`. Quote
   the "install complete" line to the user plus the manifest path.
4. **Offer a history scan** if the repo has prior commits — just warn
   about possible pre-existing leaks, don't block install.
5. **Never run `install` against a repo you don't own** without explicit
   user confirmation.

## Output

All commands write human-readable logs to stdout/stderr.
`--json` on `scan` emits gitleaks' raw JSON report.

## Prerequisites

Required: `git`, `jq`. Optional (strongly recommended):
`gitleaks`, `pre-commit`, `trufflehog`. See `references/installation.md`.

## References

- `references/installation.md` — prerequisite install commands
- `references/threat_taxonomy.md` — what we detect and why
- `references/tuning_playbook.md` — false-positive handling, custom rules
```

- [ ] **Step 2: Write SECURITY.md**

Create `SECURITY.md`:
```markdown
# Security Policy

## Reporting vulnerabilities

If you find a vulnerability in **secrets-guard itself** (not in a target
repo being scanned, and not in gitleaks/trufflehog/pre-commit which have
their own policies), please report privately:

- Email: anand.sharma1@gmail.com
- Subject: `[secrets-guard security]`

Please include:
- A description of the issue
- Steps to reproduce
- Affected version (commit SHA)
- Suggested fix, if you have one

False positives, missing rules, and tuning requests should be filed as
public GitHub issues.

## What's in scope

- Privilege escalation via the installer
- Arbitrary file write outside the target repo
- Shell injection via target repo path, settings.json content, or CLI args
- Hook scripts that fail-closed in ways that allow secret exfiltration
- Information leakage in log output

## What's out of scope

- Vulnerabilities in gitleaks, trufflehog, pre-commit, or jq — report
  those to their upstream projects.
- Regex false positives or missing detection patterns — file a public
  issue.
- Issues that require an attacker to already have write access to your
  local `.claude/settings.json` or `.gitleaks.toml`.

## Disclosure

We will acknowledge reports within 7 days and aim to ship a fix within
30 days for critical issues. Please give us reasonable time before
public disclosure.
```

- [ ] **Step 3: Write README.md**

Create `README.md`:
````markdown
# secrets-guard

A git-clone-and-go tool that installs a 3-layer secret-protection stack
into any git repo. Stops API keys, passwords, and tokens from being
written by an agent, committed locally, or pushed to GitHub.

> Not a replacement for rotating leaked credentials. If a secret landed
> in your history, rotate it — scanning is not enough.

## Three layers

| # | Layer | Mechanism | Fires on |
|---|-------|-----------|----------|
| 1 | Agent-time | Claude Code `PreToolUse` hook on Edit\|Write | Claude tries to write a file |
| 2 | Commit-time | git's native `pre-commit` hook running gitleaks | Any `git commit` — any user, any tool |
| 3 | Push-time | GitHub Actions running TruffleHog `--only-verified` | `push` / `pull_request` |

## Quick start

```bash
# One-time: install secrets-guard itself
git clone https://github.com/Anandsharma1/secrets-guard.git ~/.claude/skills/secrets-guard

# Check your host has the required tools
~/.claude/skills/secrets-guard/bin/secrets-guard preflight

# Install protection into a target repo
~/.claude/skills/secrets-guard/bin/secrets-guard install ~/Projects/my-repo
```

After install, every `git commit` in that repo runs gitleaks before
accepting — regardless of whether you, Claude, Codex, VS Code, or CI
invoked the commit.

## Prerequisites

**Required on your host:** `git`, `jq`

**Strongly recommended:** `gitleaks`, `pre-commit`, `trufflehog`

See [`references/installation.md`](references/installation.md).

## Commands

```bash
bin/secrets-guard install <target>              # all 3 layers
bin/secrets-guard install <target> --no-ci      # skip GH Actions
bin/secrets-guard install <target> --no-agent-hook
bin/secrets-guard install <target> --force      # overwrite existing configs
bin/secrets-guard uninstall <target>            # reverse install
bin/secrets-guard scan <target>                 # one-shot history scan
bin/secrets-guard preflight                     # tool availability check
```

Exit codes: `0` clean, `1` tool/env error, `2` secrets found / would overwrite.

## What gets written into your target repo

- `.pre-commit-config.yaml` — pinned gitleaks hook
- `.gitleaks.toml` — rules config (extends gitleaks defaults)
- `.secrets-guard-custom-rules.toml` — extra patterns (Anthropic, HF, etc.)
- `.github/workflows/secret-scan.yml` — TruffleHog CI job
- `.claude/hooks/block-secrets.sh` — PreToolUse script
- `.claude/settings.json` — merged with your existing hooks (backup saved)
- `.secrets-guard-manifest` — tracks what install wrote (used by uninstall)

All paths are in the target repo, tracked by a manifest, fully
reversible via `uninstall`.

## Safety properties

- **No target code execution.** Installer never runs `pip install`,
  `npm install`, `make`, or scripts from the target repo.
- **Idempotent.** Re-running `install` doesn't duplicate entries or
  overwrite user edits (use `--force` to override).
- **Reversible.** `uninstall` restores pre-merge state of
  `.claude/settings.json` from the backup saved at install time.

## Testing

```bash
bash tests/run_tests.sh
```

Tests create temp target repos, plant secrets, verify commits are
blocked, and clean up. Tests that need `gitleaks` / `pre-commit` SKIP
cleanly when those tools are missing.

## Acknowledgements

secrets-guard is composition, not reinvention. It orchestrates:

- [**gitleaks**](https://github.com/gitleaks/gitleaks) — MIT — regex + entropy secret detection
- [**trufflehog**](https://github.com/trufflesecurity/trufflehog) — AGPL-3.0 — verified credential detection
- [**pre-commit**](https://pre-commit.com/) — MIT — git hook framework

## License

[MIT](./LICENSE) — do whatever, no warranty.

## Security

See [SECURITY.md](./SECURITY.md).
````

- [ ] **Step 4: Commit**

```bash
git add SKILL.md README.md SECURITY.md
git commit -m "docs: add SKILL manifest, README, and SECURITY policy"
```

---

## Task 15: References docs (installation, threat taxonomy, tuning playbook)

**Files:**
- Create: `references/installation.md`, `references/threat_taxonomy.md`, `references/tuning_playbook.md`

- [ ] **Step 1: Write references/installation.md**

Create `references/installation.md`:
```markdown
# Installation prerequisites

secrets-guard wraps external tools. Install these on your host first.

## Required

- **git** — almost certainly already installed.
- **jq** — JSON processor. Needed for Claude `.claude/settings.json` merges.

```bash
# Debian/Ubuntu
sudo apt-get install jq

# macOS
brew install jq

# Fedora/RHEL
sudo dnf install jq
```

## Strongly recommended

### gitleaks (commit-time detection)

```bash
# macOS
brew install gitleaks

# Linux — grab the latest binary from GitHub Releases
curl -sSfL https://github.com/gitleaks/gitleaks/releases/latest/download/gitleaks_8.21.2_linux_x64.tar.gz \
  | tar -xz -C /tmp && sudo mv /tmp/gitleaks /usr/local/bin/

# Or via Go
go install github.com/gitleaks/gitleaks/v8@latest
```

### pre-commit (git hook framework)

```bash
pipx install pre-commit         # recommended (isolated)
# or
pip install --user pre-commit
# or
brew install pre-commit
```

### trufflehog (CI verified scanning)

GitHub Actions pulls trufflehog automatically — you don't need it on
your host unless you want to run it locally:

```bash
# macOS
brew install trufflehog

# Linux
curl -sSfL https://raw.githubusercontent.com/trufflesecurity/trufflehog/main/scripts/install.sh | sudo sh -s -- -b /usr/local/bin
```

## Verify

```bash
bin/secrets-guard preflight
```
```

- [ ] **Step 2: Write references/threat_taxonomy.md**

Create `references/threat_taxonomy.md`:
```markdown
# Threat Taxonomy

What secrets-guard detects and why.

## Covered by gitleaks defaults (150+ rules)

- **Cloud provider keys** — AWS access keys, GCP service account JSON, Azure storage/connection strings
- **Payment processors** — Stripe (live/test), PayPal, Square
- **Developer platforms** — GitHub personal-access tokens (PATs), GitLab tokens, Bitbucket app passwords, NPM tokens, PyPI tokens
- **Communication** — Slack webhook URLs, Slack tokens, Discord webhooks, Twilio SIDs
- **Email** — SendGrid, Mailgun, Mailchimp API keys
- **Databases** — MongoDB connection strings with credentials, PostgreSQL URLs, MySQL URLs with passwords
- **SSH/TLS** — private keys (RSA, DSA, EC, OpenSSH)
- **OAuth** — Google OAuth refresh tokens, Facebook access tokens

## Added by secrets-guard custom rules

- **Anthropic API keys** — `sk-ant-…` patterns
- **Hugging Face tokens** — `hf_…` patterns
- **Generic env-var captures** — `ANTHROPIC_API_KEY=`, `OPENAI_API_KEY=`, `AZURE_OPENAI_KEY=` with
  non-placeholder values

## Out of scope (intentionally)

- **Passwords in documentation** — too noisy; rely on allowlist
- **Secrets in `.env.example` / `.sample` files** — explicitly allowlisted
- **Internal URLs or hostnames** — not secrets
- **Code patterns that look like secrets but aren't** — e.g., UUIDs in
  test fixtures — handled via allowlist

## Defense layers and what each catches

| Layer | Catches | Misses |
|-------|---------|--------|
| Claude PreToolUse hook | Secrets Claude is about to write via Edit\|Write | Secrets you paste directly; secrets Claude writes via Bash heredoc |
| Git pre-commit hook | Staged-file secrets across all languages, regardless of who committed | Secrets committed with `--no-verify` |
| GitHub Actions (TruffleHog verified) | Live credentials in any commit on push | Secrets that rotate before the job runs |

No single layer is sufficient. All three together make leakage expensive.
```

- [ ] **Step 3: Write references/tuning_playbook.md**

Create `references/tuning_playbook.md`:
```markdown
# Tuning Playbook

## False positive: allowlist a path

Edit `.gitleaks.toml` in the target repo:
```toml
[allowlist]
paths = [
  '''tests?/fixtures/.*''',
  '''my-known-safe-dir/.*''',
]
```

## False positive: allowlist a specific string pattern

```toml
[allowlist]
regexes = [
  '''my-specific-dummy-token''',
]
```

## False positive: allowlist a specific commit (historical)

```toml
[allowlist]
commits = [
  "abc123def456...",
]
```

## Adding a custom rule for a service gitleaks defaults miss

Add to `.secrets-guard-custom-rules.toml` (or edit the main config):
```toml
[[rules]]
id = "my-service-api-key"
description = "MyService API key"
regex = '''mysvc_[A-Za-z0-9]{32}'''
keywords = ["mysvc_"]
```

## Disabling a single gitleaks default rule

```toml
[extend]
useDefault = true
disabledRules = ["generic-api-key"]
```

## Making the Claude hook warn-only instead of blocking

Edit `.claude/hooks/block-secrets.sh` in the target repo and change
the final `exit 2` to `exit 0`. You'll still see the warning on stderr.
Not recommended — but available if a specific workflow demands it.

## Bypassing for one emergency commit

```bash
git commit --no-verify -m "EMERGENCY: bypassing secret scan because ..."
```

Use sparingly, and rotate anything that slipped through. The GitHub
Actions layer will still catch verified live secrets at push time.
```

- [ ] **Step 4: Commit**

```bash
git add references/
git commit -m "docs: add installation, threat taxonomy, and tuning playbook references"
```

---

## Final verification

- [ ] **Step 1: Run full test suite**

```bash
bash tests/run_tests.sh
```
Expected: all tests pass (some SKIP if `gitleaks` or `pre-commit` missing).

- [ ] **Step 2: Dogfood — install secrets-guard into itself**

```bash
bin/secrets-guard install .
# Verify the files appear and git still works
git status
```

- [ ] **Step 3: Review directory tree**

```bash
find . -type f -not -path './.git/*' -not -path './tests/work/*' | sort
```
Expected: matches the File Structure section of this plan.

- [ ] **Step 4: Commit manifest and installed configs from dogfooding (if desired)**

```bash
git add .pre-commit-config.yaml .gitleaks.toml .secrets-guard-custom-rules.toml .github/workflows/secret-scan.yml .claude/ .secrets-guard-manifest
git commit -m "chore: dogfood secrets-guard on itself"
```

---

## Spec coverage check

| Spec requirement | Task(s) |
|------------------|---------|
| One-command install into any git repo | Task 8 |
| Universal commit-time blocking via git pre-commit | Tasks 8, 11 |
| Agent-time blocking via Claude PreToolUse | Tasks 7, 9 |
| Server-side net via GH Actions + TruffleHog | Tasks 6, 9 |
| Composable CLI, structured output | Tasks 5, 13 (`--json`) |
| Idempotent installer | Tasks 8, 11 |
| Uninstall reverses install | Task 12 |
| Preflight tool check | Task 4 |
| Scan command, standalone | Task 13 |
| `--no-ci`, `--no-agent-hook`, `--force` flags | Tasks 9, 10 |
| gitleaks for layer 2 | Tasks 6, 8 |
| trufflehog `--only-verified` for layer 3 | Task 6 |
| Custom rules (Anthropic, HF, env-var) | Task 6 |
| Allowlist skeleton | Task 6 |
| Merge into `.claude/settings.json` | Task 9 |
| Manifest tracking | Tasks 8, 9, 12 |
| SKILL.md | Task 14 |
| README.md + SECURITY.md | Task 14 |
| References docs | Task 15 |
| Regression test suite | Tasks 2, 4, 5, 7–13 |
| No target code execution | Design — validated in install.sh code review |
| Fail-open Claude hook if gitleaks absent | Task 7 |
| MIT license | Task 1 |
