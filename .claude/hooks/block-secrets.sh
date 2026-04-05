#!/usr/bin/env bash
# Claude Code PreToolUse hook installed by secrets-guard.
# Blocks Edit|Write tool calls when gitleaks detects a secret in the
# content Claude is about to write to a file.
#
# Fail-open if gitleaks or jq is not installed — the git pre-commit
# hook is the real gate. We also emit a warning to stderr so the user
# sees the degraded-mode state.
set -euo pipefail

# Fail-open on missing deps with visible warning
if ! command -v jq >/dev/null 2>&1; then
  echo "secrets-guard: jq not installed — PreToolUse hook running in degraded (pass-through) mode" >&2
  exit 0
fi
if ! command -v gitleaks >/dev/null 2>&1; then
  echo "secrets-guard: gitleaks not installed — PreToolUse hook running in degraded (pass-through) mode" >&2
  exit 0
fi

input="$(cat)"
tool="$(echo "$input" | jq -r '.tool_name // empty')"
# Only gate Edit and Write. Bash heredocs bypass this layer — documented
# limitation. Git pre-commit hook catches them.
[[ "$tool" == "Edit" || "$tool" == "Write" ]] || exit 0

content="$(echo "$input" | jq -r '.tool_input.content // .tool_input.new_string // empty')"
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
