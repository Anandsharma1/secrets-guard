#!/usr/bin/env bash
set -u
# Ensure ~/.local/bin is in PATH so tests find uv-installed tools
export PATH="$HOME/.local/bin:$PATH"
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

run_test test_harness_smoke

# --- dispatcher ---
test_dispatcher_help() {
  "$SG_BIN" --help >/dev/null 2>&1
  assert_exit_code $? 0
}

test_dispatcher_routes_preflight() {
  local out
  out="$("$SG_BIN" preflight 2>&1)" || true
  echo "$out" | grep -q "secrets-guard preflight" || { echo "  FAIL: preflight not routed"; echo "$out"; return 1; }
}

test_dispatcher_unknown_command_exits_1() {
  "$SG_BIN" bogus >/dev/null 2>&1
  assert_exit_code $? 1
}

test_dispatcher_no_args_shows_usage() {
  local out
  out="$("$SG_BIN" 2>&1)"
  echo "$out" | grep -q "USAGE:" || { echo "  FAIL: no USAGE line"; return 1; }
}

run_test test_dispatcher_help
run_test test_dispatcher_routes_preflight
run_test test_dispatcher_unknown_command_exits_1
run_test test_dispatcher_no_args_shows_usage

# --- preflight ---
test_preflight_reports_all_tools() {
  local out
  out="$(bash "$ROOT/lib/preflight.sh" 2>&1)" || true
  echo "$out" | grep -q "git" || { echo "  FAIL: no git line"; return 1; }
  echo "$out" | grep -q "jq" || { echo "  FAIL: no jq line"; return 1; }
  echo "$out" | grep -q "gitleaks" || { echo "  FAIL: no gitleaks line"; return 1; }
  echo "$out" | grep -q "pre-commit" || { echo "  FAIL: no pre-commit line"; return 1; }
  echo "$out" | grep -q "trufflehog" || { echo "  FAIL: no trufflehog line"; return 1; }
}

test_preflight_json_schema() {
  local json
  json="$("$SG_BIN" --json preflight 2>&1)" || true
  echo "$json" | jq -e '.schema_version == 1 and .command == "preflight" and (.data.required | has("git")) and (.data.required | has("jq"))' >/dev/null \
    || { echo "  FAIL: json output invalid"; echo "$json"; return 1; }
}

run_test test_preflight_reports_all_tools
run_test test_preflight_json_schema

# --- claude hook template ---
# Build a concatenated .gitleaks.toml in target (mimics what install.sh will do)
build_gitleaks_config() {
  local target="$1"
  cat "$ROOT/templates/gitleaks.toml" "$ROOT/rules/custom.toml" > "$target/.gitleaks.toml"
}

test_hook_blocks_on_anthropic_key_stdin() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks not installed"; return 0; fi
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo hook_block)"
  build_gitleaks_config "$target"
  local fakekey
  fakekey="sk-ant-api03-$(printf 'A%.0s' {1..90})"
  local payload="{\"tool_name\":\"Write\",\"tool_input\":{\"content\":\"ANTHROPIC_API_KEY=$fakekey\"}}"
  # CLAUDE_PROJECT_DIR must be set for the bash process, not echo
  echo "$payload" | CLAUDE_PROJECT_DIR="$target" bash "$hook" >/dev/null 2>&1
  assert_exit_code $? 2
}

test_hook_allows_clean_content() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks not installed"; return 0; fi
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo hook_allow)"
  build_gitleaks_config "$target"
  local payload='{"tool_name":"Write","tool_input":{"content":"hello world\nno secrets here"}}'
  echo "$payload" | CLAUDE_PROJECT_DIR="$target" bash "$hook" >/dev/null 2>&1
  assert_exit_code $? 0
}

test_hook_fail_open_when_gitleaks_absent() {
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo hook_absent)"
  local payload='{"tool_name":"Write","tool_input":{"content":"anything"}}'
  # Scrub PATH so gitleaks is not found
  CLAUDE_PROJECT_DIR="$target" PATH="/usr/bin:/bin" bash -c "echo '$payload' | bash '$hook'" 2>/dev/null
  local rc=$?
  # Fail-open means exit 0 even without gitleaks
  assert_exit_code $rc 0
}

test_hook_skips_non_write_tools() {
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local payload='{"tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}'
  echo "$payload" | bash "$hook" >/dev/null 2>&1
  assert_exit_code $? 0
}

run_test test_hook_blocks_on_anthropic_key_stdin
run_test test_hook_allows_clean_content
run_test test_hook_fail_open_when_gitleaks_absent
run_test test_hook_skips_non_write_tools

# --- install ---
test_install_writes_base_files() {
  local target; target="$(make_target_repo install_base)"
  "$SG_BIN" install "$target" >/dev/null 2>&1 || { echo "  FAIL: install exited non-zero"; return 1; }
  assert_file_exists "$target/.pre-commit-config.yaml"
  assert_file_exists "$target/.gitleaks.toml"
  assert_file_exists "$target/.github/workflows/secret-scan.yml"
  assert_file_exists "$target/.claude/hooks/block-secrets.sh"
  assert_file_exists "$target/.claude/settings.json"
  assert_file_exists "$target/.secrets-guard-manifest"
  assert_contains "$target/.pre-commit-config.yaml" "gitleaks"
  assert_contains "$target/.gitleaks.toml" "anthropic-api-key"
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
  "$SG_BIN" install "$target" >/dev/null 2>&1
  assert_file_exists "$target/.git/hooks/pre-commit"
}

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
  assert_file_absent "$target/.claude/settings.json"
  assert_file_exists "$target/.gitleaks.toml"
}

test_install_claude_hook_registered() {
  local target; target="$(make_target_repo install_hook_reg)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  jq -e '.hooks.PreToolUse[0].hooks[0].command | test("block-secrets\\.sh")' "$target/.claude/settings.json" >/dev/null \
    || { echo "  FAIL: settings.json missing our hook"; cat "$target/.claude/settings.json"; return 1; }
}

test_install_merges_existing_claude_settings() {
  local target; target="$(make_target_repo install_merge)"
  mkdir -p "$target/.claude"
  cat > "$target/.claude/settings.json" <<'JSON'
{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"echo existing"}]}]}}
JSON
  "$SG_BIN" install "$target" >/dev/null 2>&1
  jq -e '.hooks.Stop[0].hooks[0].command == "echo existing"' "$target/.claude/settings.json" >/dev/null \
    || { echo "  FAIL: existing Stop hook lost"; cat "$target/.claude/settings.json"; return 1; }
  jq -e '.hooks.PreToolUse[] | select(.hooks[0].command | test("block-secrets\\.sh"))' "$target/.claude/settings.json" >/dev/null \
    || { echo "  FAIL: our hook not merged"; return 1; }
}

test_install_preserves_user_file_without_force() {
  local target; target="$(make_target_repo install_preserve)"
  echo "# user custom" > "$target/.gitleaks.toml"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local rc=$?
  # Exit code 4 (conflict) expected
  assert_exit_code $rc 4
  assert_contains "$target/.gitleaks.toml" "user custom"
}

test_install_force_overwrites_with_backup() {
  local target; target="$(make_target_repo install_force)"
  echo "# user custom config" > "$target/.gitleaks.toml"
  "$SG_BIN" install "$target" --force >/dev/null 2>&1
  grep -q "user custom" "$target/.gitleaks.toml" && { echo "  FAIL: --force did not overwrite"; return 1; }
  assert_contains "$target/.gitleaks.toml" "secrets-guard"
  # Verify backup file exists
  ls "$target/.gitleaks.toml.sg-backup-"* >/dev/null 2>&1 || { echo "  FAIL: no backup file created"; return 1; }
}

test_install_idempotent_second_run() {
  local target; target="$(make_target_repo install_idempotent)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local first_hash; first_hash="$(sha256sum "$target/.gitleaks.toml" | awk '{print $1}')"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local second_hash; second_hash="$(sha256sum "$target/.gitleaks.toml" | awk '{print $1}')"
  assert_eq "$first_hash" "$second_hash"
  # settings.json should have exactly ONE of our hook entries, not two
  local count; count="$(jq '[.hooks.PreToolUse[]? | select(.hooks[].command | test("block-secrets\\.sh"))] | length' "$target/.claude/settings.json")"
  assert_eq "$count" "1"
}

test_install_json_output_schema() {
  local target; target="$(make_target_repo install_json)"
  local out; out="$("$SG_BIN" --json install "$target" 2>/dev/null)"
  echo "$out" | jq -e '.schema_version == 1 and .command == "install" and .status == "ok" and (.data | has("files_created"))' >/dev/null \
    || { echo "  FAIL: json schema invalid"; echo "$out"; return 1; }
}

test_install_preserves_preexisting_identical_file() {
  local target; target="$(make_target_repo install_identical)"
  cp "$ROOT/templates/pre-commit-config.yaml" "$target/.pre-commit-config.yaml"
  "$SG_BIN" install "$target" --no-agent-hook --no-ci >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  assert_file_exists "$target/.pre-commit-config.yaml"
}

test_reinstall_after_force_restores_original_file() {
  local target; target="$(make_target_repo install_reinstall_force)"
  echo "# user custom" > "$target/.gitleaks.toml"
  "$SG_BIN" install "$target" --no-agent-hook --no-ci --force >/dev/null 2>&1
  "$SG_BIN" install "$target" --no-agent-hook --no-ci >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  assert_file_exists "$target/.gitleaks.toml"
  assert_contains "$target/.gitleaks.toml" "user custom"
}

test_install_warns_before_modifying_agent_settings() {
  local target; target="$(make_target_repo install_notice)"
  local out
  out="$("$SG_BIN" install "$target" 2>&1)" || true
  echo "$out" | grep -q "about to modify coding-agent settings: .claude/settings.json" \
    || { echo "  FAIL: missing settings notice"; echo "$out"; return 1; }
  echo "$out" | grep -q "planned change: add PreToolUse matcher Edit|Write|MultiEdit" \
    || { echo "  FAIL: missing settings change details"; echo "$out"; return 1; }
}

run_test test_install_writes_base_files
run_test test_install_rejects_non_git_target
run_test test_install_runs_pre_commit_install
run_test test_install_no_ci_omits_workflow
run_test test_install_no_agent_hook_omits_claude
run_test test_install_claude_hook_registered
run_test test_install_merges_existing_claude_settings
run_test test_install_preserves_user_file_without_force
run_test test_install_force_overwrites_with_backup
run_test test_install_idempotent_second_run
run_test test_install_json_output_schema
run_test test_install_preserves_preexisting_identical_file
run_test test_reinstall_after_force_restores_original_file
run_test test_install_warns_before_modifying_agent_settings

# --- end-to-end: install then commit ---
test_install_blocks_commit_with_secret() {
  if ! command -v gitleaks >/dev/null || ! command -v pre-commit >/dev/null; then
    echo "  SKIP: gitleaks or pre-commit missing"; return 0
  fi
  local target; target="$(make_target_repo e2e_block)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  # Plant a real-shape Anthropic key
  local fakekey
  fakekey="sk-ant-api03-$(printf 'B%.0s' {1..90})"
  echo "ANTHROPIC_API_KEY=$fakekey" > "$target/leak.txt"
  git -C "$target" add leak.txt
  ( cd "$target" && git commit -m "should fail" >/dev/null 2>&1 )
  local rc=$?
  [[ "$rc" -ne 0 ]] || { echo "  FAIL: commit succeeded but should have been blocked"; return 1; }
}

test_install_allows_clean_commit() {
  if ! command -v gitleaks >/dev/null || ! command -v pre-commit >/dev/null; then
    echo "  SKIP: gitleaks or pre-commit missing"; return 0
  fi
  local target; target="$(make_target_repo e2e_clean)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  echo "just a normal line" > "$target/clean.txt"
  git -C "$target" add clean.txt
  ( cd "$target" && git commit -m "clean commit" >/dev/null 2>&1 )
  assert_exit_code $? 0
}

test_no_verify_bypasses_commit_hook() {
  # This documents the limitation: --no-verify bypasses the git hook.
  # The layer is a guardrail, not enforcement. Fixed by CI + branch protection.
  if ! command -v gitleaks >/dev/null || ! command -v pre-commit >/dev/null; then
    echo "  SKIP: gitleaks or pre-commit missing"; return 0
  fi
  local target; target="$(make_target_repo e2e_bypass)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local fakekey
  fakekey="sk-ant-api03-$(printf 'C%.0s' {1..90})"
  echo "ANTHROPIC_API_KEY=$fakekey" > "$target/leak.txt"
  git -C "$target" add leak.txt
  ( cd "$target" && git commit --no-verify -m "bypass" >/dev/null 2>&1 )
  # Commit SUCCEEDS despite secret — documented bypass.
  assert_exit_code $? 0
}

run_test test_install_blocks_commit_with_secret
run_test test_install_allows_clean_commit
run_test test_no_verify_bypasses_commit_hook

# --- uninstall ---
test_uninstall_removes_all_created_files() {
  local target; target="$(make_target_repo uninstall_clean)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1 || { echo "  FAIL: uninstall exit non-zero"; return 1; }
  assert_file_absent "$target/.pre-commit-config.yaml"
  assert_file_absent "$target/.gitleaks.toml"
  assert_file_absent "$target/.github/workflows/secret-scan.yml"
  assert_file_absent "$target/.claude/hooks/block-secrets.sh"
  assert_file_absent "$target/.claude/settings.json"
  assert_file_absent "$target/.secrets-guard-manifest"
}

test_uninstall_restores_preexisting_settings() {
  local target; target="$(make_target_repo uninstall_restore)"
  mkdir -p "$target/.claude"
  cat > "$target/.claude/settings.json" <<'JSON'
{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"echo existing"}]}]}}
JSON
  local pre_hash; pre_hash="$(sha256sum "$target/.claude/settings.json" | awk '{print $1}')"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  assert_file_exists "$target/.claude/settings.json"
  local post_hash; post_hash="$(sha256sum "$target/.claude/settings.json" | awk '{print $1}')"
  assert_eq "$post_hash" "$pre_hash"
}

test_uninstall_skips_user_modified_file() {
  local target; target="$(make_target_repo uninstall_skip)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  # User edits gitleaks config after install
  echo "# user added a line" >> "$target/.gitleaks.toml"
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  # File should still exist (user-modified)
  assert_file_exists "$target/.gitleaks.toml"
  assert_contains "$target/.gitleaks.toml" "user added a line"
  # Manifest preserved since we skipped something
  assert_file_exists "$target/.secrets-guard-manifest"
}

test_uninstall_force_removes_user_modified() {
  local target; target="$(make_target_repo uninstall_force)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  echo "# user edit" >> "$target/.gitleaks.toml"
  "$SG_BIN" uninstall "$target" --force >/dev/null 2>&1
  assert_file_absent "$target/.gitleaks.toml"
}

test_uninstall_rejects_without_manifest() {
  local target; target="$(make_target_repo uninstall_no_manifest)"
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  assert_exit_code $? 1
}

test_uninstall_json_output() {
  local target; target="$(make_target_repo uninstall_json)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local out; out="$("$SG_BIN" --json uninstall "$target" 2>/dev/null)"
  echo "$out" | jq -e '.schema_version == 1 and .command == "uninstall" and .status == "ok" and (.data.files_removed | length > 0)' >/dev/null \
    || { echo "  FAIL: uninstall json invalid"; echo "$out"; return 1; }
}

test_uninstall_removes_pre_commit_hook() {
  if ! command -v pre-commit >/dev/null; then echo "  SKIP: pre-commit missing"; return 0; fi
  local target; target="$(make_target_repo uninstall_hook)"
  "$SG_BIN" install "$target" --no-agent-hook --no-ci >/dev/null 2>&1
  assert_file_exists "$target/.git/hooks/pre-commit"
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  assert_file_absent "$target/.git/hooks/pre-commit"
  echo "after uninstall" >> "$target/README.md"
  git -C "$target" add README.md
  ( cd "$target" && git commit -m "post uninstall commit" >/dev/null 2>&1 )
  assert_exit_code $? 0
}

test_uninstall_json_reports_conflict() {
  local target; target="$(make_target_repo uninstall_json_conflict)"
  "$SG_BIN" install "$target" --no-agent-hook --no-ci >/dev/null 2>&1
  echo "# user edit" >> "$target/.gitleaks.toml"
  local out; out="$("$SG_BIN" --json uninstall "$target" 2>/dev/null)" || true
  echo "$out" | jq -e '.status == "conflict" and .exit_code == 4 and (.data.files_skipped_modified | length == 1)' >/dev/null \
    || { echo "  FAIL: uninstall json did not report conflict"; echo "$out"; return 1; }
}

run_test test_uninstall_removes_all_created_files
run_test test_uninstall_restores_preexisting_settings
run_test test_uninstall_skips_user_modified_file
run_test test_uninstall_force_removes_user_modified
run_test test_uninstall_rejects_without_manifest
run_test test_uninstall_json_output
run_test test_uninstall_removes_pre_commit_hook
run_test test_uninstall_json_reports_conflict

# --- scan ---
test_scan_finds_historical_secret() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local target; target="$(make_target_repo scan_history)"
  local fakekey
  fakekey="sk-ant-api03-$(printf 'D%.0s' {1..90})"
  echo "ANTHROPIC_API_KEY=$fakekey" > "$target/leak.txt"
  git -C "$target" add leak.txt
  git -C "$target" -c user.name=t -c user.email=t@x.com commit -q --no-verify -m "leak"
  "$SG_BIN" scan "$target" >/dev/null 2>&1
  assert_exit_code $? 3
}

test_scan_clean_repo_exits_zero() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local target; target="$(make_target_repo scan_clean)"
  "$SG_BIN" scan "$target" >/dev/null 2>&1
  assert_exit_code $? 0
}

test_scan_json_output_schema() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local target; target="$(make_target_repo scan_json)"
  local out; out="$("$SG_BIN" --json scan "$target" 2>/dev/null)"
  echo "$out" | jq -e '.schema_version == 1 and .command == "scan" and .status == "ok" and .data.total == 0 and (.data.findings | type == "array")' >/dev/null \
    || { echo "  FAIL: scan json schema invalid"; echo "$out"; return 1; }
}

test_scan_uses_target_gitleaks_toml_if_present() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local target; target="$(make_target_repo scan_config)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local out; out="$("$SG_BIN" scan "$target" 2>&1)" || true
  echo "$out" | grep -q "config: target" || { echo "  FAIL: expected config:target"; echo "$out"; return 1; }
}

run_test test_scan_finds_historical_secret
run_test test_scan_clean_repo_exits_zero
run_test test_scan_json_output_schema
run_test test_scan_uses_target_gitleaks_toml_if_present

# --- check-branch-protection (no gh auth required for misuse tests) ---
test_branch_protection_requires_owner_repo() {
  "$SG_BIN" check-branch-protection 2>/dev/null
  assert_exit_code $? 1
}

test_branch_protection_rejects_bad_format() {
  "$SG_BIN" check-branch-protection "notaformat" 2>/dev/null
  assert_exit_code $? 1
}

run_test test_branch_protection_requires_owner_repo
run_test test_branch_protection_rejects_bad_format

# --- JSON schema validation (if ajv or python jsonschema available) ---
test_all_schemas_are_valid_json() {
  for f in "$ROOT"/schemas/*.json; do
    jq -e '.["$schema"]' "$f" >/dev/null || { echo "  FAIL: $f invalid"; return 1; }
  done
}
run_test test_all_schemas_are_valid_json

# --- regression: critical bugs from deep review ---

test_install_twice_then_uninstall_settings_consistent() {
  # Critical bug #1: double-install corrupted settings.json on uninstall
  local target; target="$(make_target_repo reg_double_install)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  "$SG_BIN" install "$target" >/dev/null 2>&1
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  # settings.json should be gone (we created it both times) OR empty
  if [[ -f "$target/.claude/settings.json" ]]; then
    # If it exists, it must NOT reference block-secrets.sh
    if jq -e '.hooks.PreToolUse[]? | .hooks[]? | select(.command | test("block-secrets"))' "$target/.claude/settings.json" >/dev/null 2>&1; then
      echo "  FAIL: settings.json still references block-secrets.sh after uninstall"
      cat "$target/.claude/settings.json"
      return 1
    fi
  fi
}

test_uninstall_skip_preserves_backup() {
  # Critical bug #2: user-modified skip deleted the backup too
  local target; target="$(make_target_repo reg_preserve_backup)"
  mkdir -p "$target/.claude"
  echo '{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"echo pre"}]}]}}' > "$target/.claude/settings.json"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  # User edits settings.json
  jq '.extra_user_field = "added"' "$target/.claude/settings.json" > "$target/.claude/settings.json.tmp"
  mv "$target/.claude/settings.json.tmp" "$target/.claude/settings.json"
  "$SG_BIN" uninstall "$target" >/dev/null 2>&1
  # Backup should still exist (since restoration was skipped)
  ls "$target/.claude/settings.json.sg-backup-"* >/dev/null 2>&1 || { echo "  FAIL: backup deleted even though restore was skipped"; return 1; }
}

test_install_readonly_target_fails_loudly() {
  # Critical bug #3: read-only target silently reported success
  local target; target="$(make_target_repo reg_readonly)"
  chmod 555 "$target"  # read + execute only
  "$SG_BIN" install "$target" >/dev/null 2>&1
  local rc=$?
  chmod 755 "$target"  # cleanup
  [[ "$rc" -ne 0 ]] || { echo "  FAIL: install on read-only dir returned 0"; return 1; }
}

test_install_post_scan_with_findings_exits_3() {
  # Critical bug #4: --post-install-scan findings didn't change exit code
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local target; target="$(make_target_repo reg_post_scan)"
  # Plant a historical secret
  local fakekey
  fakekey="sk-ant-api03-$(printf 'F%.0s' {1..90})"
  echo "ANTHROPIC_API_KEY=$fakekey" > "$target/historical.txt"
  git -C "$target" add historical.txt
  git -C "$target" -c user.name=t -c user.email=t@x commit -q --no-verify -m "planted"
  "$SG_BIN" install "$target" --post-install-scan >/dev/null 2>&1
  assert_exit_code $? 3
}

test_die_emits_json_when_json_flag_set() {
  # Critical bug #5: --json mode emitted no JSON on error paths
  local out
  out="$("$SG_BIN" --json install /nonexistent/path/does/not/exist 2>/dev/null)" || true
  echo "$out" | jq -e '.schema_version == 1 and .command == "install" and .status == "misuse" and (.errors | length > 0)' >/dev/null \
    || { echo "  FAIL: die() did not emit JSON envelope"; echo "$out"; return 1; }
}

test_multiedit_hook_matcher_registered() {
  # Notable bug #6: MultiEdit was not in matcher
  local target; target="$(make_target_repo reg_multiedit)"
  "$SG_BIN" install "$target" >/dev/null 2>&1
  jq -e '.hooks.PreToolUse[0].matcher | test("MultiEdit")' "$target/.claude/settings.json" >/dev/null \
    || { echo "  FAIL: MultiEdit not in hook matcher"; cat "$target/.claude/settings.json"; return 1; }
}

test_hook_fails_open_on_malformed_json_input() {
  # Notable bug #7: hook failed-closed on malformed JSON, wedging the agent
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  echo "this is not json" | bash "$hook" 2>/dev/null
  assert_exit_code $? 0
}

test_hook_blocks_multiedit_with_secret() {
  if ! command -v gitleaks >/dev/null; then echo "  SKIP: gitleaks missing"; return 0; fi
  local hook="$ROOT/templates/claude-hook-block-secrets.sh"
  local target; target="$(make_target_repo reg_multiedit_scan)"
  build_gitleaks_config "$target"
  local fakekey
  fakekey="sk-ant-api03-$(printf 'G%.0s' {1..90})"
  local payload="{\"tool_name\":\"MultiEdit\",\"tool_input\":{\"edits\":[{\"new_string\":\"ANTHROPIC_API_KEY=$fakekey\"}]}}"
  echo "$payload" | CLAUDE_PROJECT_DIR="$target" bash "$hook" >/dev/null 2>&1
  assert_exit_code $? 2
}

test_install_skips_pre_commit_install_when_config_conflict() {
  # Notable bug #8: pre-commit install ran against user's non-gitleaks config
  if ! command -v pre-commit >/dev/null; then echo "  SKIP: pre-commit missing"; return 0; fi
  local target; target="$(make_target_repo reg_pc_conflict)"
  cat > "$target/.pre-commit-config.yaml" <<'YAML'
repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v4.5.0
    hooks:
      - id: end-of-file-fixer
YAML
  "$SG_BIN" install "$target" >/dev/null 2>&1 || true
  # .git/hooks/pre-commit should NOT have been wired since our gitleaks config didn't land
  if [[ -f "$target/.git/hooks/pre-commit" ]]; then
    echo "  FAIL: pre-commit hook wired despite config conflict (would run non-gitleaks config)"; return 1
  fi
  # User's file unchanged
  assert_contains "$target/.pre-commit-config.yaml" "end-of-file-fixer"
}

run_test test_install_twice_then_uninstall_settings_consistent
run_test test_uninstall_skip_preserves_backup
run_test test_install_readonly_target_fails_loudly
run_test test_install_post_scan_with_findings_exits_3
run_test test_die_emits_json_when_json_flag_set
run_test test_multiedit_hook_matcher_registered
run_test test_hook_fails_open_on_malformed_json_input
run_test test_hook_blocks_multiedit_with_secret
run_test test_install_skips_pre_commit_install_when_config_conflict

report_results
