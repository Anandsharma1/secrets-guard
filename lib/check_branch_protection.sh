#!/usr/bin/env bash
# Verify GitHub branch protection rules on a repo. Does NOT auto-configure.
# Uses `gh api` (requires authenticated gh CLI).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
export SG_COMMAND="check-branch-protection"
require_bash_4

OWNER_REPO=""
BRANCH=""

usage() {
  cat <<'EOF'
Usage: secrets-guard check-branch-protection <owner>/<repo> [options]

Options:
  --branch=<name>   Branch to check (default: repository's default branch)
  -h, --help        Show this message

Verifies that the target branch has protection enabled AND includes the
secrets-guard CI job as a required status check. Reports the current
state; does NOT make changes.

Requires: gh CLI, authenticated (run `gh auth login` first).
Exit codes: 0 protected correctly, 2 dep missing, 5 policy violation.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --branch=*) BRANCH="${1#*=}"; shift ;;
    --branch) BRANCH="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown flag: $1" "$SG_EXIT_MISUSE" ;;
    *)
      if [[ -z "$OWNER_REPO" ]]; then OWNER_REPO="$1"; shift
      else die "unexpected arg: $1" "$SG_EXIT_MISUSE"; fi
      ;;
  esac
done

[[ -n "$OWNER_REPO" ]] || { usage >&2; die "owner/repo required" "$SG_EXIT_MISUSE"; }
[[ "$OWNER_REPO" =~ ^[^/]+/[^/]+$ ]] || die "expected owner/repo format, got: $OWNER_REPO" "$SG_EXIT_MISUSE"
command -v gh >/dev/null 2>&1 || die "gh CLI not installed. See references/installation.md" "$SG_EXIT_DEP_MISSING"
gh auth status >/dev/null 2>&1 || die "gh not authenticated. Run 'gh auth login' first." "$SG_EXIT_DEP_MISSING"

# Determine branch — handle 404/auth failures cleanly
if [[ -z "$BRANCH" ]]; then
  repo_info="$(gh api "repos/$OWNER_REPO" 2>/dev/null)" || repo_info=""
  if [[ -z "$repo_info" ]]; then
    die "repository $OWNER_REPO not found or no access (is the name correct? are you authenticated?)" "$SG_EXIT_MISUSE"
  fi
  BRANCH="$(echo "$repo_info" | jq -r '.default_branch // empty')"
  [[ -n "$BRANCH" ]] || die "couldn't determine default branch for $OWNER_REPO" "$SG_EXIT_MISUSE"
fi

# Fetch branch protection
protection_json="$(gh api "repos/$OWNER_REPO/branches/$BRANCH/protection" 2>/dev/null || echo "")"

if [[ -z "$protection_json" ]]; then
  PROTECTED=0
  REQUIRED_CHECKS='[]'
  HAS_SECRET_SCAN=0
  STATUS="policy_violation"
  EC="$SG_EXIT_POLICY_VIOLATION"
  MESSAGE="branch '$BRANCH' has no protection rule"
else
  PROTECTED=1
  REQUIRED_CHECKS="$(echo "$protection_json" | jq -c '.required_status_checks.contexts // []')"
  if echo "$REQUIRED_CHECKS" | jq -e 'index("secret-scan / trufflehog-verified") != null' >/dev/null \
    && echo "$REQUIRED_CHECKS" | jq -e 'index("secret-scan / gitleaks-scan") != null' >/dev/null; then
    HAS_SECRET_SCAN=1
    STATUS="ok"
    EC="$SG_EXIT_OK"
    MESSAGE="branch '$BRANCH' is protected; both secret-scan checks are required"
  else
    HAS_SECRET_SCAN=0
    STATUS="policy_violation"
    EC="$SG_EXIT_POLICY_VIOLATION"
    MESSAGE="branch '$BRANCH' is protected but one or more required secret-scan checks are missing"
  fi
fi

if [[ "$SG_JSON" -eq 1 ]]; then
  jq -n \
    --arg owner "$(echo "$OWNER_REPO" | cut -d/ -f1)" \
    --arg repo "$(echo "$OWNER_REPO" | cut -d/ -f2)" \
    --arg branch "$BRANCH" \
    --arg status "$STATUS" \
    --argjson ec "$EC" \
    --arg ts "$(sg_now)" \
    --argjson protected "$PROTECTED" \
    --argjson required "$REQUIRED_CHECKS" \
    --argjson has_secret_scan "$HAS_SECRET_SCAN" \
    --arg message "$MESSAGE" \
    '{
      schema_version: 1,
      command: "check-branch-protection",
      status: $status,
      exit_code: $ec,
      timestamp: $ts,
      data: {
        owner: $owner,
        repo: $repo,
        branch: $branch,
        protected: ($protected == 1),
        required_checks: $required,
        has_secret_scan_check: ($has_secret_scan == 1),
        message: $message
      },
      warnings: [],
      errors: []
    }'
else
  echo
  echo "Repository: $OWNER_REPO"
  echo "Branch:     $BRANCH"
  echo
  if [[ "$PROTECTED" -eq 0 ]]; then
    log_err "$MESSAGE"
    echo
    log_info "Fix: https://github.com/$OWNER_REPO/settings/branches"
    log_info "   → Add rule → Branch name pattern: $BRANCH"
    log_info "   → Enable: 'Require status checks to pass before merging'"
    log_info "   → Required check: 'secret-scan / trufflehog-verified'"
    log_info "   → Required check: 'secret-scan / gitleaks-scan'"
  elif [[ "$HAS_SECRET_SCAN" -eq 0 ]]; then
    log_warn "$MESSAGE"
    echo
    log_info "Current required checks:"
    echo "$REQUIRED_CHECKS" | jq -r '.[]' | sed 's/^/  - /'
    echo
    log_info "Add these:"
    log_info "  - 'secret-scan / trufflehog-verified'"
    log_info "  - 'secret-scan / gitleaks-scan'"
  else
    log_ok "$MESSAGE"
    echo "$REQUIRED_CHECKS" | jq -r '.[]' | sed 's/^/  required: /'
  fi
fi

exit "$EC"
