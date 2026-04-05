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

report_results
