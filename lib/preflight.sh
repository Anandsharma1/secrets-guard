#!/usr/bin/env bash
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
export SG_COMMAND="preflight"

REQUIRED=(git jq)
OPTIONAL=(gitleaks pre-commit trufflehog gh)

check_tool() {
  local tool="$1" kind="$2"
  if command -v "$tool" >/dev/null 2>&1; then
    local ver
    ver="$("$tool" --version 2>&1 | head -n1 || echo unknown)"
    printf "  %-15s ok    %s\n" "$tool" "$ver"
    return 0
  else
    printf "  %-15s MISSING (%s)\n" "$tool" "$kind"
    return 1
  fi
}

build_tools_json() {
  # Args: list of "name|present|version" strings via stdin (one per line).
  # Emits JSON object keyed by tool name.
  jq -R -n '
    [inputs | select(length > 0) | capture("^(?<n>[^|]+)\\|(?<p>[01])\\|(?<v>.*)$")
      | {(.n): {present: (.p == "1"), version: .v}}]
    | add // {}
  '
}

emit_json() {
  local req_json opt_json warnings_json
  req_json="$(printf '%s\n' "${_REQ_RESULTS[@]}" | build_tools_json)"
  opt_json="$(printf '%s\n' "${_OPT_RESULTS[@]}" | build_tools_json)"
  if [[ "${#_WARNINGS[@]}" -gt 0 ]]; then
    warnings_json="$(printf '%s\n' "${_WARNINGS[@]}" | jq -R -s 'split("\n") | map(select(length>0))')"
  else
    warnings_json='[]'
  fi
  jq -n \
    --argjson req "$req_json" \
    --argjson opt "$opt_json" \
    --argjson warnings "$warnings_json" \
    --arg bash "$BASH_VERSION" \
    --arg status "$_STATUS" \
    --arg ts "$(sg_now)" \
    --argjson missing "$_MISSING_REQUIRED" \
    --argjson ec "$_EXIT_CODE" \
    '{
      schema_version: 1,
      command: "preflight",
      status: $status,
      exit_code: $ec,
      timestamp: $ts,
      data: {
        bash_version: $bash,
        required: $req,
        optional: $opt,
        missing_required: $missing
      },
      warnings: $warnings,
      errors: []
    }'
}

main() {
  # Bash version gate (preflight reports rather than hard-exit here for visibility).
  local bash_major="${BASH_VERSINFO[0]:-0}"
  _WARNINGS=()
  _REQ_RESULTS=()
  _OPT_RESULTS=()

  if [[ "$bash_major" -lt 4 ]]; then
    _WARNINGS+=("bash_lt_4: found $BASH_VERSION, secrets-guard requires >= 4.0")
  fi

  if [[ "$SG_JSON" -eq 0 ]]; then
    echo "secrets-guard preflight"
    echo "======================="
    printf "  %-15s %s\n" "bash" "$BASH_VERSION"
  fi

  _MISSING_REQUIRED=0
  local t ver present
  for t in "${REQUIRED[@]}"; do
    if command -v "$t" >/dev/null 2>&1; then
      ver="$("$t" --version 2>&1 | head -n1 | tr -d '"' || echo unknown)"
      present=1
    else
      ver=""; present=0
      _MISSING_REQUIRED=$((_MISSING_REQUIRED + 1))
    fi
    _REQ_RESULTS+=("$t|$present|$ver")
    [[ "$SG_JSON" -eq 0 ]] && check_tool "$t" required || true
  done

  for t in "${OPTIONAL[@]}"; do
    if command -v "$t" >/dev/null 2>&1; then
      ver="$("$t" --version 2>&1 | head -n1 | tr -d '"' || echo unknown)"
      present=1
    else
      ver=""; present=0
    fi
    _OPT_RESULTS+=("$t|$present|$ver")
    [[ "$SG_JSON" -eq 0 ]] && check_tool "$t" optional || true
  done

  if [[ "$_MISSING_REQUIRED" -gt 0 || "$bash_major" -lt 4 ]]; then
    _STATUS="dep_missing"
    _EXIT_CODE="$SG_EXIT_DEP_MISSING"
  else
    _STATUS="ok"
    _EXIT_CODE="$SG_EXIT_OK"
  fi

  if [[ "$SG_JSON" -eq 1 ]]; then
    emit_json
  else
    echo
    if [[ "$_MISSING_REQUIRED" -gt 0 ]]; then
      log_err "$_MISSING_REQUIRED required tool(s) missing. See references/installation.md."
    fi
    if [[ "$bash_major" -lt 4 ]]; then
      log_err "bash >= 4.0 required; found $BASH_VERSION"
    fi
    [[ "$_EXIT_CODE" -eq 0 ]] && log_ok "all required tools present"
  fi

  exit "$_EXIT_CODE"
}

main "$@"
