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
