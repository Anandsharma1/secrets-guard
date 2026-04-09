# Installation prerequisites

secrets-guard orchestrates external tools. Install these on your host.

## Required

- **git** — almost certainly already installed
- **jq** — JSON processor, needed for `.claude/settings.json` merges
- **bash >= 4.0** — required by the CLI and scripts

```bash
# Debian/Ubuntu
sudo apt-get install jq

# macOS
brew install jq
brew install bash

# Fedora/RHEL
sudo dnf install jq
```

## Strongly recommended

### gitleaks (layer 2, commit-time + scan)

```bash
# macOS
brew install gitleaks

# Linux (grab pinned binary)
curl -sSfL https://github.com/gitleaks/gitleaks/releases/download/v8.21.2/gitleaks_8.21.2_linux_x64.tar.gz | tar -xz -C /tmp
sudo mv /tmp/gitleaks /usr/local/bin/
chmod +x /usr/local/bin/gitleaks

# Or via Go
go install github.com/gitleaks/gitleaks/v8@v8.21.2
```

### pre-commit (layer 2, wires the git hook)

```bash
# Recommended: isolated install
pipx install pre-commit
# or
uv tool install pre-commit

# pip
pip install --user pre-commit

# Homebrew
brew install pre-commit
```

### trufflehog (layer 3, CI only — GitHub Actions pulls it)

You only need it on your host if you want to run verified scans
locally. CI doesn't need it on your machine.

```bash
# macOS
brew install trufflehog

# Linux
curl -sSfL https://raw.githubusercontent.com/trufflesecurity/trufflehog/main/scripts/install.sh \
  | sudo sh -s -- -b /usr/local/bin v3.90.1
```

### gh (layer 4, branch protection check)

```bash
# macOS
brew install gh

# Linux — see https://github.com/cli/cli/blob/trunk/docs/install_linux.md
```

After install: `gh auth login`

## Verify

```bash
bin/secrets-guard preflight
```

Expected output (all present):
```
  bash            5.x.x...
  git             ok    git version 2.x.x
  jq              ok    jq-1.7
  gitleaks        ok    gitleaks version 8.21.2
  pre-commit      ok    pre-commit 4.x.x
  trufflehog      ok    trufflehog 3.90.x
  gh              ok    gh version 2.x.x
```

Optional tools showing `MISSING` are fine — install lands but that
layer is skipped or runs in degraded mode.

## Notes for public repo maintainers

- Keep scanner/tool versions pinned and update intentionally:
  - gitleaks rev in `templates/pre-commit-config.yaml`
  - trufflehog and gitleaks-action pins in `templates/github-workflow.yml`
- Run `bash tests/run_tests.sh` before tagging releases.
- If uninstall reports warnings (for example, user-modified files),
  review and resolve those before documenting rollback as complete.
