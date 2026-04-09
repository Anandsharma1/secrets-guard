#!/usr/bin/env bash
# install.sh — install secrets-guard as a Claude Code user-level skill
set -euo pipefail

SKILL_NAME="secrets-guard"
SKILL_DIR="${HOME}/.claude/skills/${SKILL_NAME}"
LOCAL_BIN="${HOME}/.local/bin"
META_FILE="${SKILL_DIR}/.meta.json"
RUNTIME_DIRS=(bin lib templates rules schemas references)
RUNTIME_FILES=(SKILL.md VERSION)

# ---------------------------------------------------------------------------
# Resolve source directory (handles symlinks)
# ---------------------------------------------------------------------------
resolve_source_dir() {
  local src="${BASH_SOURCE[0]}"
  while [[ -L "$src" ]]; do
    local dir
    dir="$(cd -P "$(dirname "$src")" && pwd)"
    src="$(readlink "$src")"
    [[ "$src" != /* ]] && src="$dir/$src"
  done
  cd -P "$(dirname "$src")" && pwd
}

SOURCE_DIR="$(resolve_source_dir)"
SOURCE_VERSION="$(cat "${SOURCE_DIR}/VERSION" 2>/dev/null | tr -d '[:space:]')"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()  { printf '\033[1;34m[info]\033[0m  %s\n' "$*"; }
ok()    { printf '\033[1;32m[ok]\033[0m    %s\n' "$*"; }
warn()  { printf '\033[1;33m[warn]\033[0m  %s\n' "$*"; }
die()   { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

iso_now() { date -u +"%Y-%m-%dT%H:%M:%S"; }

# Read a key from the metadata JSON (lightweight, no jq dependency)
meta_read() {
  local key="$1"
  if [[ -f "$META_FILE" ]]; then
    sed -n "s/.*\"${key}\": *\"\([^\"]*\)\".*/\1/p" "$META_FILE" | head -1
  fi
}

# Write metadata JSON
meta_write() {
  local version="$1" installed_at="$2" updated_at="$3"
  cat > "$META_FILE" <<EOF
{
  "version": "${version}",
  "installed_at": "${installed_at}",
  "updated_at": "${updated_at}"
}
EOF
}

# ---------------------------------------------------------------------------
# Source validation
# ---------------------------------------------------------------------------
[[ -d "${SOURCE_DIR}/bin" ]]     || die "Cannot find bin/ in ${SOURCE_DIR}."
[[ -f "${SOURCE_DIR}/SKILL.md" ]] || die "Cannot find SKILL.md in ${SOURCE_DIR}."
[[ -n "$SOURCE_VERSION" ]]        || die "Cannot read VERSION in ${SOURCE_DIR}."

# ---------------------------------------------------------------------------
# Parse flags
# ---------------------------------------------------------------------------
FORCE=false
SKIP_PATH=false
UNINSTALL=false
SHOW_VERSION=false
INSTALL_DEPS=false

usage() {
  cat <<'EOF'
Usage: install.sh [OPTIONS]

Install secrets-guard as a Claude Code user-level skill.

OPTIONS:
  --force         Overwrite existing installation (backs up first)
  --no-path       Skip adding the binary to ~/.local/bin
  --install-deps  Auto-install missing optional tools (gitleaks, pre-commit, trufflehog, gh)
  --uninstall     Remove a previous installation
  --version       Show source version and installed version
  -h, --help      Show this message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --force)         FORCE=true; shift ;;
    --no-path)       SKIP_PATH=true; shift ;;
    --install-deps)  INSTALL_DEPS=true; shift ;;
    --uninstall)     UNINSTALL=true; shift ;;
    --version)       SHOW_VERSION=true; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               die "Unknown option: $1" ;;
  esac
done

# ---------------------------------------------------------------------------
# --version
# ---------------------------------------------------------------------------
if [[ "$SHOW_VERSION" == true ]]; then
  echo "Source version:    ${SOURCE_VERSION}"
  installed="$(meta_read version)"
  if [[ -n "$installed" ]]; then
    echo "Installed version: ${installed}"
    installed_at="$(meta_read installed_at)"
    updated_at="$(meta_read updated_at)"
    [[ -n "$installed_at" ]] && echo "Installed at:      ${installed_at}"
    [[ -n "$updated_at" ]]  && echo "Last updated:      ${updated_at}"
  else
    echo "Installed version: (not installed)"
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# Uninstall
# ---------------------------------------------------------------------------
if [[ "$UNINSTALL" == true ]]; then
  info "Uninstalling secrets-guard skill..."

  # Remove global Claude hook
  if [[ -f "${HOME}/.claude/hooks/block-secrets.sh" ]]; then
    rm -f "${HOME}/.claude/hooks/block-secrets.sh"
    ok "Removed ${HOME}/.claude/hooks/block-secrets.sh"
  fi

  # Remove hook entry from user-level settings.json
  if [[ -f "${HOME}/.claude/settings.json" ]] && command -v jq >/dev/null 2>&1; then
    has_hook="$(jq '
      (.hooks.PreToolUse // [])
      | map(select(.hooks[]?.command | test("block-secrets\\.sh")))
      | length
    ' "${HOME}/.claude/settings.json" 2>/dev/null || echo 0)"
    if [[ "$has_hook" -gt 0 ]]; then
      tmp_settings="$(mktemp)"
      jq '
        .hooks.PreToolUse //= []
        | .hooks.PreToolUse |= map(
            select((.hooks // []) | all(.command | test("block-secrets\\.sh") | not))
          )
      ' "${HOME}/.claude/settings.json" > "$tmp_settings" && mv "$tmp_settings" "${HOME}/.claude/settings.json"
      ok "Removed PreToolUse hook from ${HOME}/.claude/settings.json"
    fi
  fi

  # Remove PATH symlink
  if [[ -L "${LOCAL_BIN}/secrets-guard" ]]; then
    rm -f "${LOCAL_BIN}/secrets-guard"
    ok "Removed ${LOCAL_BIN}/secrets-guard"
  fi

  # Remove skill directory
  if [[ -d "$SKILL_DIR" ]]; then
    rm -rf "$SKILL_DIR"
    ok "Removed ${SKILL_DIR}"
  else
    warn "Skill directory not found at ${SKILL_DIR} — nothing to remove."
  fi
  ok "Uninstall complete."
  exit 0
fi

# ---------------------------------------------------------------------------
# Prerequisites
# ---------------------------------------------------------------------------

# Detect platform for install hints
detect_platform() {
  if [[ "$(uname -s)" == "Darwin" ]]; then
    echo "macos"
  elif [[ -f /etc/debian_version ]]; then
    echo "debian"
  elif [[ -f /etc/redhat-release ]]; then
    echo "redhat"
  else
    echo "linux"
  fi
}

# Return the install command for a missing tool on this platform
install_hint() {
  local tool="$1" platform="$2"
  case "${tool}:${platform}" in
    jq:macos)        echo "brew install jq" ;;
    jq:debian)       echo "sudo apt-get install -y jq" ;;
    jq:redhat)       echo "sudo dnf install -y jq" ;;
    jq:*)            echo "# install jq — see https://jqlang.github.io/jq/download/" ;;
    gitleaks:macos)  echo "brew install gitleaks" ;;
    gitleaks:*)      echo "curl -sSfL https://github.com/gitleaks/gitleaks/releases/download/v8.21.2/gitleaks_8.21.2_linux_x64.tar.gz | tar -xz -C /tmp && sudo mv /tmp/gitleaks /usr/local/bin/" ;;
    pre-commit:macos) echo "brew install pre-commit" ;;
    pre-commit:*)    echo "pipx install pre-commit || pip install --user pre-commit" ;;
    trufflehog:macos) echo "brew install trufflehog" ;;
    trufflehog:*)    echo "curl -sSfL https://raw.githubusercontent.com/trufflesecurity/trufflehog/main/scripts/install.sh | sudo sh -s -- -b /usr/local/bin v3.90.1" ;;
    gh:macos)        echo "brew install gh" ;;
    gh:debian)       echo "# see https://github.com/cli/cli/blob/trunk/docs/install_linux.md" ;;
    gh:*)            echo "# see https://github.com/cli/cli/blob/trunk/docs/install_linux.md" ;;
    *)               echo "# install ${tool} manually" ;;
  esac
}

# Try to install a tool using the platform hint
try_install() {
  local tool="$1" platform="$2"
  local cmd
  cmd="$(install_hint "$tool" "$platform")"
  # Skip comment-only hints (can't auto-install)
  if [[ "$cmd" == \#* ]]; then
    warn "Cannot auto-install ${tool}. Install manually:"
    warn "  ${cmd}"
    return 1
  fi
  info "Installing ${tool}: ${cmd}"
  if eval "$cmd"; then
    ok "Installed ${tool}."
    return 0
  else
    warn "Failed to install ${tool}. Install manually:"
    warn "  ${cmd}"
    return 1
  fi
}

info "Checking prerequisites..."
PLATFORM="$(detect_platform)"
missing_required=()
missing_optional=()
found_required=()
found_optional=()

for cmd in git jq; do
  if command -v "$cmd" >/dev/null 2>&1; then
    found_required+=("$cmd")
  else
    missing_required+=("$cmd")
  fi
done

for cmd in gitleaks pre-commit trufflehog gh; do
  if command -v "$cmd" >/dev/null 2>&1; then
    found_optional+=("$cmd")
  else
    missing_optional+=("$cmd")
  fi
done

# Report everything upfront
echo ""
for cmd in "${found_required[@]}"; do
  ok "  ${cmd} (required)"
done
for cmd in "${found_optional[@]}"; do
  ok "  ${cmd} (optional)"
done
for cmd in "${missing_required[@]}"; do
  printf '\033[1;31m[MISS]\033[0m  %s (required)\n' "$cmd"
done
for cmd in "${missing_optional[@]}"; do
  printf '\033[1;33m[MISS]\033[0m  %s (optional)\n' "$cmd"
done
echo ""

# Required tools — must be present
if [[ ${#missing_required[@]} -gt 0 ]]; then
  warn "Install required tools first:"
  for tool in "${missing_required[@]}"; do
    warn "  $(install_hint "$tool" "$PLATFORM")"
  done
  die "Cannot continue without required tools."
fi

# Optional tools — show commands or auto-install
if [[ ${#missing_optional[@]} -gt 0 ]]; then
  if [[ "$INSTALL_DEPS" == true ]]; then
    info "Auto-installing missing optional tools..."
    still_missing=()
    for tool in "${missing_optional[@]}"; do
      if ! try_install "$tool" "$PLATFORM"; then
        still_missing+=("$tool")
      fi
    done
    if [[ ${#still_missing[@]} -gt 0 ]]; then
      warn "Could not install: ${still_missing[*]} — some layers will be degraded."
    else
      ok "All optional tools installed."
    fi
  else
    warn "Install commands for your platform (${PLATFORM}):"
    for tool in "${missing_optional[@]}"; do
      warn "  ${tool}:  $(install_hint "$tool" "$PLATFORM")"
    done
    echo ""
    info "Or re-run with --install-deps to auto-install them."
    info "Continuing with degraded protection..."
  fi
else
  ok "All prerequisites found."
fi

# ---------------------------------------------------------------------------
# Update detection
# ---------------------------------------------------------------------------
if [[ -d "$SKILL_DIR" ]] && [[ "$FORCE" != true ]]; then
  installed_version="$(meta_read version)"
  if [[ "$installed_version" == "$SOURCE_VERSION" ]]; then
    ok "secrets-guard ${SOURCE_VERSION} is already installed and up to date."
    exit 0
  elif [[ -n "$installed_version" ]]; then
    info "Updating secrets-guard: ${installed_version} → ${SOURCE_VERSION}"
    # Proceed with install — treat as in-place update
  else
    die "${SKILL_DIR} already exists (no version metadata). Use --force to overwrite."
  fi
fi

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------

# Preserve metadata for updates
prev_installed_at=""
if [[ -f "$META_FILE" ]]; then
  prev_installed_at="$(meta_read installed_at)"
fi

# Handle --force on existing install
if [[ -d "$SKILL_DIR" ]] && [[ "$FORCE" == true ]]; then
  backup="${SKILL_DIR}.bak.$(date +%Y%m%d%H%M%S)"
  info "Backing up existing installation to ${backup}"
  mv "$SKILL_DIR" "$backup"
fi

# Remove stale files on version upgrade (skip if already removed by --force)
if [[ -d "$SKILL_DIR" ]]; then
  rm -rf "$SKILL_DIR"
fi

info "Installing secrets-guard ${SOURCE_VERSION} to ${SKILL_DIR}"
mkdir -p "$SKILL_DIR"

for dir in "${RUNTIME_DIRS[@]}"; do
  if [[ -d "${SOURCE_DIR}/${dir}" ]]; then
    cp -r "${SOURCE_DIR}/${dir}" "${SKILL_DIR}/${dir}"
  fi
done

for file in "${RUNTIME_FILES[@]}"; do
  if [[ -f "${SOURCE_DIR}/${file}" ]]; then
    cp "${SOURCE_DIR}/${file}" "${SKILL_DIR}/${file}"
  fi
done

chmod +x "${SKILL_DIR}/bin/secrets-guard"

# Write metadata
now="$(iso_now)"
installed_at="${prev_installed_at:-$now}"
meta_write "$SOURCE_VERSION" "$installed_at" "$now"

ok "Skill files installed (v${SOURCE_VERSION})"

# ---------------------------------------------------------------------------
# Layer 1: Global Claude Code PreToolUse hook
# ---------------------------------------------------------------------------
CLAUDE_DIR="${HOME}/.claude"
CLAUDE_HOOKS_DIR="${CLAUDE_DIR}/hooks"
CLAUDE_SETTINGS="${CLAUDE_DIR}/settings.json"
HOOK_SCRIPT="${CLAUDE_HOOKS_DIR}/block-secrets.sh"

info "Installing global Claude PreToolUse hook (Layer 1)..."

# Copy hook script
mkdir -p "$CLAUDE_HOOKS_DIR"
cp "${SOURCE_DIR}/templates/claude-hook-block-secrets.sh" "$HOOK_SCRIPT"
chmod +x "$HOOK_SCRIPT"
ok "Installed ${HOOK_SCRIPT}"

# Merge hook into user-level settings.json
if command -v jq >/dev/null 2>&1; then
  # Create settings.json if it doesn't exist
  if [[ ! -f "$CLAUDE_SETTINGS" ]]; then
    echo '{}' > "$CLAUDE_SETTINGS"
  fi

  # Check if hook is already registered
  has_hook="$(jq '
    (.hooks.PreToolUse // [])
    | map(select(.hooks[]?.command | test("block-secrets\\.sh")))
    | length
  ' "$CLAUDE_SETTINGS" 2>/dev/null || echo 0)"

  if [[ "$has_hook" -gt 0 ]]; then
    ok "PreToolUse hook already registered in ${CLAUDE_SETTINGS}"
  else
    # Back up before modifying
    cp "$CLAUDE_SETTINGS" "${CLAUDE_SETTINGS}.sg-backup.$(date +%Y%m%d%H%M%S)"

    tmp_settings="$(mktemp)"
    jq --arg hook_path "$HOOK_SCRIPT" '
      .hooks //= {}
      | .hooks.PreToolUse //= []
      | .hooks.PreToolUse += [{
          "matcher": "Edit|Write|MultiEdit",
          "hooks": [{
            "type": "command",
            "command": $hook_path,
            "timeout": 10
          }]
        }]
    ' "$CLAUDE_SETTINGS" > "$tmp_settings" && mv "$tmp_settings" "$CLAUDE_SETTINGS"
    ok "PreToolUse hook registered in ${CLAUDE_SETTINGS}"
  fi
else
  warn "jq not available — cannot auto-register hook in settings.json."
  warn "Add this manually to ~/.claude/settings.json under hooks.PreToolUse:"
  warn '  {"matcher": "Edit|Write|MultiEdit", "hooks": [{"type": "command", "command": "'"$HOOK_SCRIPT"'", "timeout": 10}]}'
fi

# ---------------------------------------------------------------------------
# PATH setup
# ---------------------------------------------------------------------------
if [[ "$SKIP_PATH" != true ]]; then
  mkdir -p "$LOCAL_BIN"
  ln -sf "${SKILL_DIR}/bin/secrets-guard" "${LOCAL_BIN}/secrets-guard"
  ok "Linked secrets-guard → ${LOCAL_BIN}/secrets-guard"

  if ! echo "$PATH" | tr ':' '\n' | grep -qx "$LOCAL_BIN"; then
    warn "${LOCAL_BIN} is not in your PATH."
    warn "Add this to your shell profile (~/.bashrc or ~/.zshrc):"
    warn "  export PATH=\"\${HOME}/.local/bin:\${PATH}\""
  else
    ok "secrets-guard is available on your PATH"
  fi
fi

# ---------------------------------------------------------------------------
# Verify
# ---------------------------------------------------------------------------
info "Verifying installation..."
if "${SKILL_DIR}/bin/secrets-guard" preflight >/dev/null 2>&1; then
  ok "Preflight passed."
elif "${SKILL_DIR}/bin/secrets-guard" --help >/dev/null 2>&1; then
  ok "Binary works (preflight skipped — optional tools may be missing)."
else
  warn "Binary installed but verification failed. Run manually:"
  warn "  ${SKILL_DIR}/bin/secrets-guard preflight"
fi

echo ""
ok "secrets-guard v${SOURCE_VERSION} installed as a Claude Code skill."
info "Claude Code will discover it automatically in new sessions."
info "Run 'secrets-guard install <target-repo>' to protect a repo."
