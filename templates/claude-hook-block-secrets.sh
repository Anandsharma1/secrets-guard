#!/usr/bin/env bash
# Claude Code PreToolUse hook installed by secrets-guard.
# Blocks Edit|Write|MultiEdit tool calls when gitleaks detects a secret
# in the content Claude is about to write to a file.
#
# Fail-open policy:
#   - Missing jq or gitleaks → pass-through with stderr warning
#   - Malformed JSON input → pass-through (don't wedge the agent)
#   - jq parse errors on expected fields → pass-through
# The git pre-commit hook is the real gate; this layer is best-effort.
set -uo pipefail

# Fail-open on missing deps with visible warning
if ! command -v jq >/dev/null 2>&1; then
  echo "secrets-guard: jq not installed — PreToolUse hook in degraded (pass-through) mode" >&2
  exit 0
fi
if ! command -v gitleaks >/dev/null 2>&1; then
  echo "secrets-guard: gitleaks not installed — PreToolUse hook in degraded (pass-through) mode" >&2
  exit 0
fi

input="$(cat)" || exit 0
# Validate input JSON; fail-open if unparseable
if ! echo "$input" | jq -e '.' >/dev/null 2>&1; then
  echo "secrets-guard: received non-JSON hook input — pass-through" >&2
  exit 0
fi

tool="$(echo "$input" | jq -r '.tool_name // empty' 2>/dev/null || echo "")"
# Gate Edit, Write, and MultiEdit. Bash heredoc writes bypass this layer
# (documented limitation); git pre-commit hook catches them.
[[ "$tool" == "Edit" || "$tool" == "Write" || "$tool" == "MultiEdit" ]] || exit 0

# Extract content to scan. MultiEdit has an edits[] array; concatenate
# all new_string values. Edit has new_string, Write has content.
content=""
case "$tool" in
  Write)
    content="$(echo "$input" | jq -r '.tool_input.content // empty' 2>/dev/null)"
    ;;
  Edit)
    content="$(echo "$input" | jq -r '.tool_input.new_string // empty' 2>/dev/null)"
    ;;
  MultiEdit)
    content="$(echo "$input" | jq -r '[.tool_input.edits[]?.new_string] | join("\n")' 2>/dev/null)"
    ;;
esac
[[ -n "$content" ]] || exit 0

config_arg=()
if [[ -n "${CLAUDE_PROJECT_DIR:-}" && -f "$CLAUDE_PROJECT_DIR/.gitleaks.toml" ]]; then
  config_arg=(-c "$CLAUDE_PROJECT_DIR/.gitleaks.toml")
fi

if echo "$content" | gitleaks stdin --no-banner "${config_arg[@]}" >/dev/null 2>&1; then
  exit 0
else
  echo "BLOCKED by secrets-guard: gitleaks detected a secret in the content Claude was about to write." >&2
  echo "Remove the secret, or if this is a false positive, add an allowlist entry in .gitleaks.toml." >&2
  exit 2
fi
