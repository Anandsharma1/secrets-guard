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

run_test test_harness_smoke

report_results
