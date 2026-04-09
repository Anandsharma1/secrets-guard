#!/usr/bin/env bash
# Install secrets-guard layers into a target git repo.
# Spec v2: hash-tracked manifest, per-file conflict policy, jq settings merge.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
export SG_COMMAND="install"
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
PREVIOUS_MANIFEST=""
if [[ -f "$MANIFEST" ]]; then
  PREVIOUS_MANIFEST="$(mktemp)"
  cp "$MANIFEST" "$PREVIOUS_MANIFEST" || die "failed to snapshot prior manifest" "$SG_EXIT_INTERNAL"
fi

prior_manifest_record() {
  local relpath="$1"
  [[ -n "$PREVIOUS_MANIFEST" && -f "$PREVIOUS_MANIFEST" ]] || return 1
  awk -F'\t' -v rel="$relpath" '
    $0 !~ /^#/ && $0 !~ /^$/ && $2 == rel { rec = $0 }
    END {
      if (rec != "") print rec
      else exit 1
    }
  ' "$PREVIOUS_MANIFEST"
}

prior_manifest_kind() {
  local relpath="$1"
  local rec
  rec="$(prior_manifest_record "$relpath" 2>/dev/null)" || return 1
  printf '%s\n' "$rec" | awk -F'\t' '{print $1}'
}

prior_manifest_pre_hash() {
  local relpath="$1"
  local rec
  rec="$(prior_manifest_record "$relpath" 2>/dev/null)" || return 1
  printf '%s\n' "$rec" | awk -F'\t' '{print $4}'
}

prior_manifest_extra() {
  local relpath="$1"
  local rec
  rec="$(prior_manifest_record "$relpath" 2>/dev/null)" || return 1
  printf '%s\n' "$rec" | awk -F'\t' '{print $5}'
}

# Read prior manifest (if any) to track settings.json ownership across installs.
# Needed to prevent backup-pollution on repeated installs and to preserve
# uninstall provenance for files first installed with --force.
PRIOR_SETTINGS_STATE="none"   # one of: none, created, merged
PRIOR_SETTINGS_BACKUP=""      # filename of pre-existing backup, if any
if prior_kind="$(prior_manifest_kind ".claude/settings.json" 2>/dev/null)"; then
  if [[ "$prior_kind" == "CREATED" ]]; then
    PRIOR_SETTINGS_STATE="created"
  elif [[ "$prior_kind" == "MERGED" ]]; then
    PRIOR_SETTINGS_STATE="merged"
    PRIOR_SETTINGS_BACKUP="$(prior_manifest_extra ".claude/settings.json" 2>/dev/null || true)"
  fi
fi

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
  local prior_kind="" prior_pre="-" prior_extra="-"
  prior_kind="$(prior_manifest_kind "$dst_rel" 2>/dev/null || true)"
  prior_pre="$(prior_manifest_pre_hash "$dst_rel" 2>/dev/null || echo "-")"
  prior_extra="$(prior_manifest_extra "$dst_rel" 2>/dev/null || echo "-")"
  mkdir -p "$dst_dir"

  if [[ -f "$dst" ]]; then
    if cmp -s "$src" "$dst"; then
      log_info "unchanged: $desc"
      _FILES_SKIPPED+=("$dst_rel")
      local h; h="$(sg_sha256 "$dst")"
      case "$prior_kind" in
        CREATED)
          manifest_record CREATED "$dst_rel" "$h" "-" "-"
          ;;
        OVERWROTE)
          manifest_record OVERWROTE "$dst_rel" "$h" "$prior_pre" "$prior_extra"
          ;;
        *)
          # File existed before this install and already matched our template.
          # Keep it out of uninstall ownership to avoid deleting user-owned files.
          manifest_record PRESERVED "$dst_rel" "$h" "$h" "preexisting-identical"
          ;;
      esac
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
    cp "$dst" "$backup" || die "failed to back up (permissions? disk full?): $dst_rel" "$SG_EXIT_INTERNAL"
    cp "$src" "$dst" || die "failed to write (permissions?): $dst_rel" "$SG_EXIT_INTERNAL"
    local post_hash; post_hash="$(sg_sha256 "$dst")"
    log_ok "overwrote (backup at $(basename "$backup")): $desc"
    _FILES_OVERWRITTEN+=("$dst_rel")
    manifest_record OVERWROTE "$dst_rel" "$post_hash" "$pre_hash" "$TS_SAFE"
  else
    cp "$src" "$dst" || die "failed to write (permissions? disk full?): $dst_rel" "$SG_EXIT_INTERNAL"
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

emit_agent_settings_notice() {
  local settings_rel=".claude/settings.json"
  local action="create"
  if [[ -f "$TARGET/$settings_rel" ]]; then
    action="merge"
  fi
  # IMPORTANT: Any mutation of coding-agent settings files (Claude today,
  # other agents later) must emit a clear user notice BEFORE writing:
  # file path, exact change being added, and merge/backup behavior.
  log_warn "about to modify coding-agent settings: $settings_rel ($action)"
  log_warn "planned change: add PreToolUse matcher Edit|Write|MultiEdit -> .claude/hooks/block-secrets.sh"
  log_warn "merge behavior: preserve existing hooks; back up pre-existing settings.json before replacing content"
  _WARNINGS+=("agent_settings_change_notice:.claude/settings.json:add PreToolUse Edit|Write|MultiEdit -> .claude/hooks/block-secrets.sh; preserve existing hooks; backup pre-existing file")
}

# Install & register Claude PreToolUse hook via jq-based merge into settings.json.
install_claude_hook() {
  require_cmd jq
  install_file "$SG_TEMPLATES/claude-hook-block-secrets.sh" ".claude/hooks/block-secrets.sh" ".claude/hooks/block-secrets.sh"
  chmod +x "$TARGET/.claude/hooks/block-secrets.sh" 2>/dev/null || true

  local settings="$TARGET/.claude/settings.json"
  mkdir -p "$(dirname "$settings")"
  emit_agent_settings_notice

  if [[ ! -f "$settings" ]]; then
    # Fresh creation
    echo '{}' > "$settings"
    local post_hash; post_hash="$(sg_sha256 "$settings")"
    manifest_record CREATED ".claude/settings.json" "$post_hash" "-" "-"
  elif [[ "$PRIOR_SETTINGS_STATE" == "created" ]]; then
    # We created this file on a prior install. Don't create a new backup —
    # treat as CREATED again (idempotent re-install).
    log_info "settings.json owned by secrets-guard (prior install); no backup needed"
    manifest_record CREATED ".claude/settings.json" "-" "-" "-"
  else
    # Validate JSON before touching it
    if ! jq -e '.' "$settings" >/dev/null 2>&1; then
      _WARNINGS+=("settings.json at $settings is malformed JSON; use --force to back up and replace")
      if [[ "$FORCE" -eq 0 ]]; then
        log_err ".claude/settings.json is malformed JSON. Use --force to back up and replace."
        _STATUS="conflict"
        _EXIT_CODE="$SG_EXIT_CONFLICT"
        return 0
      fi
      # --force: back up and replace with {}
      cp "$settings" "$settings.sg-backup-$TS_SAFE" || die "failed to back up malformed settings.json" "$SG_EXIT_INTERNAL"
      echo '{}' > "$settings"
    fi

    local pre_hash; pre_hash="$(sg_sha256 "$settings")"
    local backup_ts="$TS_SAFE"
    if [[ "$PRIOR_SETTINGS_STATE" == "merged" && -n "$PRIOR_SETTINGS_BACKUP" && -f "$settings.sg-backup-$PRIOR_SETTINGS_BACKUP" ]]; then
      # Reuse existing backup from prior install — don't create redundant copy
      backup_ts="$PRIOR_SETTINGS_BACKUP"
      log_info "reusing prior settings.json backup (sg-backup-$backup_ts)"
    else
      cp "$settings" "$settings.sg-backup-$backup_ts" || die "failed to back up settings.json" "$SG_EXIT_INTERNAL"
    fi
    # Track backup via MERGED record's EXTRA column — not as separate CREATED
    manifest_record MERGED ".claude/settings.json" "-" "$pre_hash" "$backup_ts"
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
        "matcher": "Edit|Write|MultiEdit",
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
    _WARNINGS+=("post_install_scan_skipped_no_gitleaks")
    return 0
  fi
  log_info "running post-install history scan..."
  local findings; findings="$(mktemp)"
  ( cd "$TARGET" && gitleaks detect --source . --no-banner --report-format json --report-path "$findings" >/dev/null 2>&1 ) || true
  local count; count="$(jq 'length' "$findings" 2>/dev/null || echo 0)"
  if [[ "$count" -gt 0 ]]; then
    log_warn "post-install scan found $count finding(s) in git history — ROTATE THESE CREDENTIALS NOW"
    jq -r '.[] | "  - \(.RuleID) \(.File):\(.StartLine)"' "$findings" 2>/dev/null | head -20
    _WARNINGS+=("post_install_scan_found_$count")
    _POST_INSTALL_FINDINGS="$count"
    # Exit-code 3 (findings) takes precedence over conflict (4) only if no
    # conflicts; conflicts stay priority.
    if [[ "$_STATUS" == "ok" ]]; then
      _STATUS="findings"
      _EXIT_CODE="$SG_EXIT_FINDINGS"
    fi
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

# Wire git's native pre-commit hook — only if our config landed AND it
# references gitleaks. Wiring a user's non-gitleaks config would be a
# silent layer-2 regression.
_pre_commit_config_has_gitleaks=0
if [[ -f "$TARGET/.pre-commit-config.yaml" ]] && grep -q "gitleaks/gitleaks" "$TARGET/.pre-commit-config.yaml" 2>/dev/null; then
  _pre_commit_config_has_gitleaks=1
fi

if [[ "$_pre_commit_config_has_gitleaks" -eq 0 ]]; then
  log_warn "skipping 'pre-commit install': .pre-commit-config.yaml doesn't reference gitleaks"
  log_warn "merge our gitleaks entry into your existing config, or run install --force"
  _WARNINGS+=("pre_commit_config_missing_gitleaks")
elif command -v pre-commit >/dev/null 2>&1; then
  if ( cd "$TARGET" && pre-commit install >/dev/null 2>&1 ); then
    log_ok "git pre-commit hook wired"
    manifest_record HOOK_INSTALLED ".git/hooks/pre-commit" "-" "-" "pre-commit"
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
  if [[ "${#_FILES_CONFLICTED[@]}" -gt 0 ]]; then
    log_warn "install completed with conflicts: $TARGET"
    log_warn "skipped (use --force to overwrite): ${_FILES_CONFLICTED[*]}"
  else
    log_ok "install complete: $TARGET"
  fi
  log_info "manifest: $MANIFEST"
  echo
  if [[ -n "${_POST_INSTALL_FINDINGS:-}" ]]; then
    log_warn "!!! post-install scan found $_POST_INSTALL_FINDINGS secret(s) in git history !!!"
    log_warn "Next steps:"
    log_warn "  1. ROTATE each exposed credential immediately"
    log_warn "  2. Remove from git history (git filter-repo, or archive & restart)"
    log_warn "  3. Then commit the secrets-guard configs"
  else
    log_info "Next steps:"
    log_info "  1. Review the files installed above"
    log_info "  2. Commit: git add . && git commit -m \"chore: install secrets-guard\""
    log_info "  3. Set up GitHub branch protection: secrets-guard check-branch-protection <owner>/<repo>"
  fi
fi

exit "$_EXIT_CODE"
