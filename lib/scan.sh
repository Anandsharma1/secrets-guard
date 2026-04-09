#!/usr/bin/env bash
# Scan a repo for secrets. Default: working tree (local files on disk).
# With --history: scan git commit history instead.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
export SG_COMMAND="scan"
require_bash_4

TARGET=""
SCAN_HISTORY=false

usage() {
  cat <<'EOF'
Usage: secrets-guard scan <target-repo> [OPTIONS]

Scans a repo for secrets via gitleaks. Default mode scans local files
(working tree). Use --history to scan git commit history instead.

OPTIONS:
  --history       Scan git commit history instead of working tree
  -h, --help      Show this message

Exit codes: 0 clean, 1 misuse, 2 dep missing, 3 findings, 10 internal
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)  usage; exit 0 ;;
    --history)  SCAN_HISTORY=true; shift ;;
    -*)         die "unknown flag: $1" "$SG_EXIT_MISUSE" ;;
    *)          TARGET="$1"; shift ;;
  esac
done

[[ -n "$TARGET" ]] || { usage >&2; die "target repo path required" "$SG_EXIT_MISUSE"; }
[[ -d "$TARGET" ]] || die "not a directory: $TARGET" "$SG_EXIT_MISUSE"
TARGET="$(cd "$TARGET" && pwd)"
assert_git_repo "$TARGET"
require_cmd git
command -v gitleaks >/dev/null 2>&1 || die "gitleaks not installed. See references/installation.md" "$SG_EXIT_DEP_MISSING"

# ---------------------------------------------------------------------------
# Config resolution: target's own if present, else secrets-guard's default.
# ---------------------------------------------------------------------------
tmp_config=""
if [[ -f "$TARGET/.gitleaks.toml" ]]; then
  config_source="target"
  config_path="$TARGET/.gitleaks.toml"
else
  tmp_config="$(mktemp "${TMPDIR:-/tmp}/secrets-guard-gitleaks.XXXXXX")"
  mv "$tmp_config" "$tmp_config.toml"
  tmp_config="$tmp_config.toml"
  cat "$SG_TEMPLATES/gitleaks.toml" "$SG_RULES/custom.toml" > "$tmp_config"
  config_source="secrets-guard default"
  config_path="$tmp_config"
fi

report_file="$(mktemp -t secrets-guard-scan-XXXXXX.json)"
trap 'rm -f "$report_file" ${tmp_config:-}' EXIT

# ---------------------------------------------------------------------------
# Run gitleaks
# ---------------------------------------------------------------------------
if [[ "$SCAN_HISTORY" == true ]]; then
  scan_mode="history"
  log_info "scanning git history in $TARGET..."
else
  scan_mode="local"
  log_info "scanning local files in $TARGET..."
fi

set +e
if [[ "$SCAN_HISTORY" == true ]]; then
  ( cd "$TARGET" && gitleaks detect --source . -c "$config_path" --report-format json --report-path "$report_file" --no-banner >/dev/null 2>&1 )
else
  ( cd "$TARGET" && gitleaks detect --no-git --source . -c "$config_path" --report-format json --report-path "$report_file" --no-banner >/dev/null 2>&1 )
fi
rc=$?
set -e

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
if [[ ! -s "$report_file" ]]; then
  echo '[]' > "$report_file"
fi
count="$(jq 'length' "$report_file" 2>/dev/null || echo 0)"

if [[ "$SG_JSON" -eq 1 ]]; then
  jq -n \
    --arg target "$TARGET" \
    --arg ts "$(sg_now)" \
    --arg config "$config_source" \
    --arg mode "$scan_mode" \
    --argjson findings "$(cat "$report_file")" \
    --argjson count "$count" \
    --arg status "$([[ "$count" -eq 0 ]] && echo ok || echo findings)" \
    --argjson ec "$([[ "$count" -eq 0 ]] && echo 0 || echo 3)" \
    '{
      schema_version: 1,
      command: "scan",
      status: $status,
      exit_code: $ec,
      timestamp: $ts,
      data: {
        target: $target,
        mode: $mode,
        config_source: $config,
        total: $count,
        findings: ($findings | map({rule_id: .RuleID, file: .File, line: .StartLine, commit: (.Commit // "n/a"), description: .Description, match: .Match[:80]}))
      },
      warnings: [],
      errors: []
    }'
else
  echo
  if [[ "$count" -eq 0 ]]; then
    log_ok "scan clean: no findings in $TARGET (mode: $scan_mode)"
    log_info "config: $config_source"
    exit "$SG_EXIT_OK"
  fi
  log_warn "scan found $count finding(s) in $TARGET (mode: $scan_mode)"
  log_info "config: $config_source"
  echo
  # Grouped by rule for readability
  jq -r '
    group_by(.RuleID) | .[] |
    "### \(.[0].RuleID) (\(length) occurrence\(if length==1 then "" else "s" end))\n" +
    (map("  - \(.File):\(.StartLine)  [\(.Commit[:7] // "local")]  \(.Description)") | .[0:10] | join("\n")) +
    (if length>10 then "\n  ... \(length-10) more" else "" end)
  ' "$report_file" 2>/dev/null || cat "$report_file"
  echo
  if [[ "$SCAN_HISTORY" == true ]]; then
    log_warn "Next steps:"
    log_warn "  1. For each finding, rotate the credential FIRST (don't try to remediate history first)"
    log_warn "  2. Then remove from history: git filter-repo, or archive and restart"
    log_warn "  3. If false positive: add to .gitleaks.toml allowlist (see references/tuning_playbook.md)"
  else
    log_warn "Next steps:"
    log_warn "  1. Remove the secret from the file and use an env var or secrets manager instead"
    log_warn "  2. If already committed: rotate the credential, then clean history"
    log_warn "  3. If false positive: add to .gitleaks.toml allowlist (see references/tuning_playbook.md)"
  fi
fi

if [[ "$count" -gt 0 ]]; then
  exit "$SG_EXIT_FINDINGS"
fi
exit "$SG_EXIT_OK"
