#!/usr/bin/env bash
# Install secrets-guard layers into a target git repo.
# Spec v2: hash-tracked manifest, per-file conflict policy, jq settings merge.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
require_bash_4

# --- Flags ---
FORCE=0
NO_CI=0
NO_AGENT_HOOK=0
POST_INSTALL_SCAN=0
TARGET=""

usage() {
  cat <<'EOF'
Usage: secrets-guard install <target-repo> [options]

Options:
  --no-ci                Skip GitHub Actions workflow
  --no-agent-hook        Skip Claude Code PreToolUse hook
  --force                Overwrite existing config files (with backup)
  --post-install-scan    Run history scan after install, surface findings
  -h, --help             Show this message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --force)              FORCE=1; shift ;;
    --no-ci)              NO_CI=1; shift ;;
    --no-agent-hook)      NO_AGENT_HOOK=1; shift ;;
    --post-install-scan)  POST_INSTALL_SCAN=1; shift ;;
    -h|--help)            usage; exit 0 ;;
    -*)                   die "unknown flag: $1" "$SG_EXIT_MISUSE" ;;
    *)
      if [[ -z "$TARGET" ]]; then TARGET="$1"; shift
      else die "unexpected arg: $1" "$SG_EXIT_MISUSE"; fi
      ;;
  esac
done

[[ -n "$TARGET" ]] || { usage >&2; die "target repo path required" "$SG_EXIT_MISUSE"; }
[[ -d "$TARGET" ]] || die "not a directory: $TARGET" "$SG_EXIT_MISUSE"
TARGET="$(cd "$TARGET" && pwd)"
require_cmd git
assert_git_repo "$TARGET"

MANIFEST="$TARGET/.secrets-guard-manifest"
TS_SAFE="$(date -u +%Y%m%dT%H%M%SZ)"

# Arrays for JSON/report output
_FILES_CREATED=()
_FILES_SKIPPED=()
_FILES_CONFLICTED=()
_FILES_OVERWRITTEN=()
_WARNINGS=()
_SETTINGS_MERGED=0
_STATUS="ok"
_EXIT_CODE="$SG_EXIT_OK"

# Write a manifest record. Format v2:
#   RECORD_TYPE\tREL_PATH\tPOST_HASH\tPRE_HASH\tEXTRA
manifest_record() {
  local rtype="$1" relpath="$2" post="${3:-}" pre="${4:--}" extra="${5:--}"
  printf "%s\t%s\t%s\t%s\t%s\n" "$rtype" "$relpath" "$post" "$pre" "$extra" >> "$MANIFEST"
}

# Start a fresh manifest
init_manifest() {
  {
    echo "# secrets-guard manifest v2 — generated $(sg_now)"
    echo "# format: RECORD_TYPE<TAB>REL_PATH<TAB>POST_INSTALL_SHA256<TAB>PRE_EXISTING_SHA256<TAB>EXTRA"
  } > "$MANIFEST"
}

# install_file SRC DST_REL DESCRIPTION
# Applies per-file conflict policy from spec v2.
install_file() {
  local src="$1" dst_rel="$2" desc="$3"
  local dst="$TARGET/$dst_rel"
  local dst_dir; dst_dir="$(dirname "$dst")"
  mkdir -p "$dst_dir"

  if [[ -f "$dst" ]]; then
    if cmp -s "$src" "$dst"; then
      log_info "unchanged: $desc"
      _FILES_SKIPPED+=("$dst_rel")
      # Still track in manifest so uninstall knows we "own" it
      local h; h="$(sg_sha256 "$dst")"
      manifest_record CREATED "$dst_rel" "$h" "-" "-"
      return 0
    fi
    if [[ "$FORCE" -eq 0 ]]; then
      log_warn "conflict (use --force to overwrite): $desc"
      _FILES_CONFLICTED+=("$dst_rel")
      manifest_record SKIPPED "$dst_rel" "-" "-" "user-modified"
      return 0
    fi
    # --force path: backup + overwrite
    local pre_hash; pre_hash="$(sg_sha256 "$dst")"
    local backup="$dst.sg-backup-$TS_SAFE"
    cp "$dst" "$backup"
    cp "$src" "$dst"
    local post_hash; post_hash="$(sg_sha256 "$dst")"
    log_ok "overwrote (backup at $(basename "$backup")): $desc"
    _FILES_OVERWRITTEN+=("$dst_rel")
    manifest_record OVERWROTE "$dst_rel" "$post_hash" "$pre_hash" "$(basename "$backup")"
  else
    cp "$src" "$dst"
    local post_hash; post_hash="$(sg_sha256 "$dst")"
    log_ok "wrote: $desc"
    _FILES_CREATED+=("$dst_rel")
    manifest_record CREATED "$dst_rel" "$post_hash" "-" "-"
  fi
}

# Install .gitleaks.toml = gitleaks.toml + custom.toml concatenated.
install_gitleaks_config() {
  local tmp; tmp="$(mktemp)"
  cat "$SG_TEMPLATES/gitleaks.toml" "$SG_RULES/custom.toml" > "$tmp"
  install_file "$tmp" ".gitleaks.toml" ".gitleaks.toml"
  rm -f "$tmp"
}

# Install & register Claude PreToolUse hook via jq-based merge into settings.json.
install_claude_hook() {
  require_cmd jq
  install_file "$SG_TEMPLATES/claude-hook-block-secrets.sh" ".claude/hooks/block-secrets.sh" ".claude/hooks/block-secrets.sh"
  chmod +x "$TARGET/.claude/hooks/block-secrets.sh" 2>/dev/null || true

  local settings="$TARGET/.claude/settings.json"
  mkdir -p "$(dirname "$settings")"

  if [[ ! -f "$settings" ]]; then
    echo '{}' > "$settings"
    local post_hash; post_hash="$(sg_sha256 "$settings")"
    manifest_record CREATED ".claude/settings.json" "$post_hash" "-" "-"
  else
    # Validate JSON before touching it
    if ! jq -e '.' "$settings" >/dev/null 2>&1; then
      _WARNINGS+=("settings.json at $settings is malformed JSON; use --force to back up and replace")
      log_err ".claude/settings.json is malformed JSON. Aborting hook merge."
      if [[ "$FORCE" -eq 0 ]]; then
        _STATUS="conflict"
        _EXIT_CODE="$SG_EXIT_CONFLICT"
        return 0
      fi
      # --force: back up and replace with {}
      cp "$settings" "$settings.sg-backup-$TS_SAFE"
      echo '{}' > "$settings"
    fi

    local pre_hash; pre_hash="$(sg_sha256 "$settings")"
    # Only back up if no sg-backup already present
    if ! ls "$settings.sg-backup"* >/dev/null 2>&1; then
      cp "$settings" "$settings.sg-backup-$TS_SAFE"
      manifest_record CREATED ".claude/settings.json.sg-backup-$TS_SAFE" "$pre_hash" "-" "-"
    fi
    manifest_record MERGED ".claude/settings.json" "-" "$pre_hash" "$TS_SAFE"
  fi

  # jq merge: remove any prior block-secrets.sh entry, then add ours
  local tmp; tmp="$(mktemp)"
  jq '
    .hooks //= {}
    | .hooks.PreToolUse //= []
    | .hooks.PreToolUse |= map(
        select((.hooks // []) | all(.command | test("block-secrets\\.sh") | not))
      )
    | .hooks.PreToolUse += [{
        "matcher": "Edit|Write",
        "hooks": [{
          "type": "command",
          "command": ".claude/hooks/block-secrets.sh",
          "timeout": 10
        }]
      }]
  ' "$settings" > "$tmp" && mv "$tmp" "$settings"

  # Update manifest: refresh post-hash for settings.json (whether CREATED or MERGED)
  local post_merge_hash; post_merge_hash="$(sg_sha256 "$settings")"
  local tmp2; tmp2="$(mktemp)"
  awk -v h="$post_merge_hash" '
    BEGIN{FS=OFS="\t"}
    ($1=="MERGED" || $1=="CREATED") && $2==".claude/settings.json" {$3=h}
    {print}
  ' "$MANIFEST" > "$tmp2" && mv "$tmp2" "$MANIFEST"

  _SETTINGS_MERGED=1
  log_ok "Claude PreToolUse hook registered in .claude/settings.json"
}

run_post_install_scan() {
  if ! command -v gitleaks >/dev/null 2>&1; then
    log_warn "post-install scan requested but gitleaks not installed — skipping"
    return 0
  fi
  log_info "running post-install history scan..."
  local findings; findings="$(mktemp)"
  ( cd "$TARGET" && gitleaks detect --source . --no-banner --report-format json --report-path "$findings" >/dev/null 2>&1 ) || true
  local count; count="$(jq 'length' "$findings" 2>/dev/null || echo 0)"
  if [[ "$count" -gt 0 ]]; then
    log_warn "post-install scan found $count finding(s) in git history"
    jq -r '.[] | "  - \(.RuleID) \(.File):\(.StartLine)"' "$findings" 2>/dev/null | head -20
    _WARNINGS+=("post_install_scan_found_$count")
  else
    log_ok "post-install scan: clean history"
  fi
  rm -f "$findings"
}

to_json_array() {
  if [[ $# -eq 0 ]]; then echo '[]'; return; fi
  printf '%s\n' "$@" | jq -R -s 'split("\n") | map(select(length>0))'
}

emit_json_report() {
  local created skipped conflicted overwritten warnings
  created="$(to_json_array "${_FILES_CREATED[@]+"${_FILES_CREATED[@]}"}")"
  skipped="$(to_json_array "${_FILES_SKIPPED[@]+"${_FILES_SKIPPED[@]}"}")"
  conflicted="$(to_json_array "${_FILES_CONFLICTED[@]+"${_FILES_CONFLICTED[@]}"}")"
  overwritten="$(to_json_array "${_FILES_OVERWRITTEN[@]+"${_FILES_OVERWRITTEN[@]}"}")"
  warnings="$(to_json_array "${_WARNINGS[@]+"${_WARNINGS[@]}"}")"
  jq -n \
    --arg status "$_STATUS" \
    --argjson ec "$_EXIT_CODE" \
    --arg target "$TARGET" \
    --arg ts "$(sg_now)" \
    --argjson created "$created" \
    --argjson skipped "$skipped" \
    --argjson conflicted "$conflicted" \
    --argjson overwritten "$overwritten" \
    --argjson settings_merged "$_SETTINGS_MERGED" \
    --arg manifest_path "$MANIFEST" \
    --argjson warnings "$warnings" \
    '{
      schema_version: 1,
      command: "install",
      status: $status,
      exit_code: $ec,
      timestamp: $ts,
      data: {
        target: $target,
        files_created: $created,
        files_skipped: $skipped,
        files_conflicted: $conflicted,
        files_overwritten: $overwritten,
        settings_merged: ($settings_merged == 1),
        manifest_path: $manifest_path
      },
      warnings: $warnings,
      errors: []
    }'
}

# --- Main flow ---
init_manifest

# Layer 2: gitleaks + pre-commit
install_file "$SG_TEMPLATES/pre-commit-config.yaml" ".pre-commit-config.yaml" ".pre-commit-config.yaml"
install_gitleaks_config

# Wire git's native pre-commit hook
if command -v pre-commit >/dev/null 2>&1; then
  if ( cd "$TARGET" && pre-commit install >/dev/null 2>&1 ); then
    log_ok "git pre-commit hook wired"
  else
    log_warn "pre-commit install failed; run 'pre-commit install' manually in target"
    _WARNINGS+=("pre_commit_install_failed")
  fi
else
  log_warn "pre-commit not installed; skipping hook wiring. Install and run 'pre-commit install' in target repo."
  _WARNINGS+=("pre_commit_not_installed")
fi

# Layer 3: GitHub Actions workflow
if [[ "$NO_CI" -eq 0 ]]; then
  install_file "$SG_TEMPLATES/github-workflow.yml" ".github/workflows/secret-scan.yml" ".github/workflows/secret-scan.yml"
else
  log_info "skipped: GitHub workflow (--no-ci)"
fi

# Layer 1: Claude Code PreToolUse hook
if [[ "$NO_AGENT_HOOK" -eq 0 ]]; then
  install_claude_hook
else
  log_info "skipped: Claude agent hook (--no-agent-hook)"
fi

# Optional post-install history scan
if [[ "$POST_INSTALL_SCAN" -eq 1 ]]; then
  run_post_install_scan
fi

# Compute final status
if [[ "${#_FILES_CONFLICTED[@]}" -gt 0 && "$_STATUS" == "ok" ]]; then
  _STATUS="conflict"
  _EXIT_CODE="$SG_EXIT_CONFLICT"
fi

if [[ "$SG_JSON" -eq 1 ]]; then
  emit_json_report
else
  echo
  log_ok "install complete: $TARGET"
  log_info "manifest: $MANIFEST"
  if [[ "${#_FILES_CONFLICTED[@]}" -gt 0 ]]; then
    log_warn "conflicts (not installed): ${_FILES_CONFLICTED[*]}"
    log_warn "use --force to backup + overwrite"
  fi
  echo
  log_info "Next steps:"
  log_info "  1. Review the files installed above"
  log_info "  2. Commit: git add . && git commit -m \"chore: install secrets-guard\""
  log_info "  3. Set up GitHub branch protection: secrets-guard check-branch-protection <owner>/<repo>"
fi

exit "$_EXIT_CODE"
