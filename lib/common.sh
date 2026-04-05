#!/usr/bin/env bash
# Shared utilities for secrets-guard library scripts.
# Sourced, not executed.

# --- Granular exit codes (spec v2) ---
readonly SG_EXIT_OK=0
readonly SG_EXIT_MISUSE=1
readonly SG_EXIT_DEP_MISSING=2
readonly SG_EXIT_FINDINGS=3
readonly SG_EXIT_CONFLICT=4
readonly SG_EXIT_POLICY_VIOLATION=5
readonly SG_EXIT_INTERNAL=10

# Colors (disabled if not a TTY or NO_COLOR set)
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_RED=$'\033[31m'; C_YELLOW=$'\033[33m'; C_GREEN=$'\033[32m'; C_DIM=$'\033[2m'; C_RESET=$'\033[0m'
else
  C_RED=""; C_YELLOW=""; C_GREEN=""; C_DIM=""; C_RESET=""
fi

# When --json is active, suppress human-readable stdout logs (they'd
# corrupt the JSON output). Warnings and errors still go to stderr.
log_info()  { [[ "${SG_JSON:-0}" -eq 1 ]] || echo "${C_DIM}[secrets-guard]${C_RESET} $*"; }
log_warn()  { echo "${C_YELLOW}[secrets-guard WARN]${C_RESET} $*" >&2; }
log_err()   { echo "${C_RED}[secrets-guard ERROR]${C_RESET} $*" >&2; }
log_ok()    { [[ "${SG_JSON:-0}" -eq 1 ]] || echo "${C_GREEN}[secrets-guard]${C_RESET} $*"; }

die() {
  local msg="$1"
  local code="${2:-$SG_EXIT_MISUSE}"
  if [[ "${SG_JSON:-0}" -eq 1 ]]; then
    # Emit schema-v1 error envelope to stdout so orchestrators can parse
    local status
    case "$code" in
      "$SG_EXIT_MISUSE") status="misuse" ;;
      "$SG_EXIT_DEP_MISSING") status="dep_missing" ;;
      "$SG_EXIT_CONFLICT") status="conflict" ;;
      "$SG_EXIT_FINDINGS") status="findings" ;;
      "$SG_EXIT_POLICY_VIOLATION") status="policy_violation" ;;
      "$SG_EXIT_INTERNAL") status="internal_error" ;;
      *) status="internal_error" ;;
    esac
    local cmd="${SG_COMMAND:-unknown}"
    jq -n \
      --arg status "$status" \
      --argjson ec "$code" \
      --arg ts "$(sg_now)" \
      --arg cmd "$cmd" \
      --arg err "$msg" \
      '{schema_version:1, command:$cmd, status:$status, exit_code:$ec, timestamp:$ts, data:{}, warnings:[], errors:[$err]}'
  else
    log_err "$msg"
  fi
  exit "$code"
}

# Check Bash >= 4.0
require_bash_4() {
  if [[ "${BASH_VERSINFO[0]:-0}" -lt 4 ]]; then
    log_err "secrets-guard requires Bash >= 4.0 (found ${BASH_VERSION:-unknown})."
    log_err "On macOS: 'brew install bash' then re-run with the newer bash."
    exit "$SG_EXIT_DEP_MISSING"
  fi
}

# Resolve SG_ROOT if not already exported (supports running lib/*.sh directly).
if [[ -z "${SG_ROOT:-}" ]]; then
  SG_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
: "${SG_TEMPLATES:=$SG_ROOT/templates}"
: "${SG_RULES:=$SG_ROOT/rules}"
: "${SG_SCHEMAS:=$SG_ROOT/schemas}"
: "${SG_JSON:=0}"
export SG_ROOT SG_TEMPLATES SG_RULES SG_SCHEMAS SG_JSON

# Require commands; exit with SG_EXIT_DEP_MISSING if any missing.
require_cmd() {
  local missing=()
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    die "missing required tools: ${missing[*]}" "$SG_EXIT_DEP_MISSING"
  fi
}

# Check that a directory is the root of a git working tree.
# Uses pwd -P (canonical) to correctly handle symlinked paths.
assert_git_repo() {
  local dir="$1"
  [[ -d "$dir" ]] || die "not a directory: $dir" "$SG_EXIT_MISUSE"
  # Detect bare repos (no working tree to install into)
  if git -C "$dir" rev-parse --is-bare-repository 2>/dev/null | grep -q true; then
    die "bare repo — no working tree to install into: $dir" "$SG_EXIT_MISUSE"
  fi
  git -C "$dir" rev-parse --show-toplevel >/dev/null 2>&1 || die "not a git repo: $dir" "$SG_EXIT_MISUSE"
  local top; top="$(cd "$(git -C "$dir" rev-parse --show-toplevel)" && pwd -P)"
  local abs; abs="$(cd "$dir" && pwd -P)"
  [[ "$abs" == "$top" ]] || die "path is inside a git repo but not its root: $dir (root is $top)" "$SG_EXIT_MISUSE"
}

# Compute SHA-256 of a file (first column of output).
sg_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    die "no sha256sum or shasum available" "$SG_EXIT_DEP_MISSING"
  fi
}

# Emit ISO-8601 UTC timestamp.
sg_now() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}
