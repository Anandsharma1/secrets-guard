#!/usr/bin/env bash
# Reverse what install wrote, using hash-tracked manifest v2.
# Spec v2: integrity check — refuse to delete files user has edited
# after install (unless --force).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
export SG_COMMAND="uninstall"
require_bash_4

FORCE=0
TARGET=""

usage() {
  cat <<'EOF'
Usage: secrets-guard uninstall <target-repo> [options]

Options:
  --force    Delete user-modified files we installed
  -h         Show this message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown flag: $1" "$SG_EXIT_MISUSE" ;;
    *) TARGET="$1"; shift ;;
  esac
done

[[ -n "$TARGET" ]] || { usage >&2; die "target repo path required" "$SG_EXIT_MISUSE"; }
[[ -d "$TARGET" ]] || die "not a directory: $TARGET" "$SG_EXIT_MISUSE"
TARGET="$(cd "$TARGET" && pwd)"
assert_git_repo "$TARGET"

MANIFEST="$TARGET/.secrets-guard-manifest"
[[ -f "$MANIFEST" ]] || die "no manifest at $MANIFEST — nothing to uninstall" "$SG_EXIT_MISUSE"

_FILES_REMOVED=()
_FILES_SKIPPED_MODIFIED=()
_SETTINGS_RESTORED=0
_WARNINGS=()
_STATUS="ok"
_EXIT_CODE="$SG_EXIT_OK"

# Pass 1: restore MERGED (settings.json) from backup.
# Pass 2: delete CREATED files (with integrity check).
# Pass 3: cleanup empty dirs + manifest.

# --- Pass 1: restore from backup for MERGED entries ---
while IFS=$'\t' read -r kind rel post pre extra; do
  [[ "$kind" == "MERGED" ]] || continue
  local_settings="$TARGET/$rel"
  backup="$local_settings.sg-backup-$extra"
  if [[ -f "$backup" ]]; then
    # Integrity check: does current file hash match what install wrote?
    current_hash=""
    if [[ -f "$local_settings" ]]; then
      current_hash="$(sg_sha256 "$local_settings")"
    fi
    if [[ "$current_hash" != "$post" && "$FORCE" -eq 0 ]]; then
      log_warn "user-modified since install (skipping, use --force): $rel"
      _FILES_SKIPPED_MODIFIED+=("$rel")
      continue
    fi
    mv "$backup" "$local_settings"
    log_ok "restored: $rel (from backup)"
    _SETTINGS_RESTORED=1
  else
    log_warn "no backup for merged file: $rel"
  fi
done < <(grep -v '^#' "$MANIFEST" | grep -v '^$' || true)

# --- Pass 1.5: remove git hook we wired, before deleting config files ---
if grep -q '^HOOK_INSTALLED	\.git/hooks/pre-commit	' "$MANIFEST" 2>/dev/null; then
  if command -v pre-commit >/dev/null 2>&1; then
    if ( cd "$TARGET" && pre-commit uninstall >/dev/null 2>&1 ); then
      log_ok "removed: .git/hooks/pre-commit"
      _FILES_REMOVED+=(".git/hooks/pre-commit")
    else
      log_warn "failed to uninstall pre-commit hook cleanly"
      _WARNINGS+=("pre_commit_uninstall_failed")
    fi
  else
    log_warn "pre-commit not installed; leaving .git/hooks/pre-commit in place"
    _WARNINGS+=("pre_commit_uninstall_skipped_no_binary")
  fi
fi

# --- Pass 2: delete CREATED and OVERWROTE files ---
while IFS=$'\t' read -r kind rel post pre extra; do
  [[ "$kind" == "CREATED" || "$kind" == "OVERWROTE" ]] || continue
  full="$TARGET/$rel"

  # Skip backups already consumed by Pass 1
  if [[ "$rel" == *.sg-backup-* && ! -f "$full" ]]; then continue; fi

  if [[ ! -f "$full" ]]; then
    log_info "already absent: $rel"
    continue
  fi

  # Integrity check: hash match?
  current_hash="$(sg_sha256 "$full")"
  if [[ "$kind" == "CREATED" && "$current_hash" != "$post" && "$FORCE" -eq 0 ]]; then
    log_warn "user-modified since install (skipping, use --force): $rel"
    _FILES_SKIPPED_MODIFIED+=("$rel")
    continue
  fi

  if [[ "$kind" == "OVERWROTE" ]]; then
    # OVERWROTE has a pre-install backup we should restore
    backup="$TARGET/$rel.sg-backup-$extra"
    if [[ -f "$backup" ]]; then
      if [[ "$current_hash" != "$post" && "$FORCE" -eq 0 ]]; then
        log_warn "user-modified since install (skipping, use --force): $rel"
        _FILES_SKIPPED_MODIFIED+=("$rel")
        continue
      fi
      mv "$backup" "$full"
      log_ok "restored: $rel (from overwrite backup)"
      _FILES_REMOVED+=("$rel")
      continue
    fi
  fi

  rm -f "$full"
  log_ok "removed: $rel"
  _FILES_REMOVED+=("$rel")
done < <(grep -v '^#' "$MANIFEST" | grep -v '^$' || true)

# --- Pass 3: cleanup empty dirs ---
for d in .claude/hooks .claude .github/workflows .github; do
  full="$TARGET/$d"
  if [[ -d "$full" ]] && rmdir "$full" 2>/dev/null; then
    log_info "removed empty dir: $d"
  fi
done

if [[ "${#_FILES_SKIPPED_MODIFIED[@]}" -gt 0 || "${#_WARNINGS[@]}" -gt 0 ]]; then
  _STATUS="conflict"
  _EXIT_CODE="$SG_EXIT_CONFLICT"
fi

# Remove the manifest itself (unless there were skipped files we want to preserve state for)
if [[ "$_EXIT_CODE" -eq "$SG_EXIT_OK" ]]; then
  rm -f "$MANIFEST"
else
  log_info "manifest preserved (some files skipped): $MANIFEST"
fi

# --- JSON output ---
to_json_array() {
  if [[ $# -eq 0 ]]; then echo '[]'; return; fi
  printf '%s\n' "$@" | jq -R -s 'split("\n") | map(select(length>0))'
}

if [[ "$SG_JSON" -eq 1 ]]; then
  jq -n \
    --arg status "$_STATUS" \
    --argjson ec "$_EXIT_CODE" \
    --arg target "$TARGET" \
    --arg ts "$(sg_now)" \
    --argjson removed "$(to_json_array "${_FILES_REMOVED[@]+"${_FILES_REMOVED[@]}"}")" \
    --argjson skipped_mod "$(to_json_array "${_FILES_SKIPPED_MODIFIED[@]+"${_FILES_SKIPPED_MODIFIED[@]}"}")" \
    --argjson settings_restored "$_SETTINGS_RESTORED" \
    --argjson warnings "$(to_json_array "${_WARNINGS[@]+"${_WARNINGS[@]}"}")" \
    '{
      schema_version: 1,
      command: "uninstall",
      status: $status,
      exit_code: $ec,
      timestamp: $ts,
      data: {
        target: $target,
        files_removed: $removed,
        files_skipped_modified: $skipped_mod,
        settings_restored: ($settings_restored == 1),
        manifest_found: true
      },
      warnings: $warnings,
      errors: []
    }'
else
  log_ok "uninstall complete: $TARGET"
  if [[ "${#_FILES_SKIPPED_MODIFIED[@]}" -gt 0 ]]; then
    echo
    log_warn "skipped ${#_FILES_SKIPPED_MODIFIED[@]} user-modified file(s): ${_FILES_SKIPPED_MODIFIED[*]}"
    log_warn "re-run with --force to delete them anyway"
  fi
fi

exit "$_EXIT_CODE"
