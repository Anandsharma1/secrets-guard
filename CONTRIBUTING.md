# Contributing

Thanks for contributing to `secrets-guard`.

## Ground rules

- Security vulnerabilities in `secrets-guard` itself go to private
  reporting only. See `SECURITY.md`.
- False positives, missing detection rules, docs fixes, and feature
  requests should be filed as public GitHub issues.
- Keep changes scoped and reversible. Avoid unrelated refactors in the
  same PR.

## Development setup

Prerequisites:
- `git`
- `jq`
- `bash >= 4.0`
- recommended for full test coverage: `gitleaks`, `pre-commit`

Run tests:

```bash
bash tests/run_tests.sh
```

## Pull request checklist

Before opening a PR:

1. Keep branch up to date with the default branch.
2. Run `bash tests/run_tests.sh` locally.
3. Update docs when behavior changes:
   - `README.md`
   - `references/*` as needed
   - `schemas/*.v1.json` if JSON contracts changed
4. Include a clear rollback story for install/uninstall behavior changes.
5. Add or update tests for bug fixes and edge cases.

## Commit style

Preferred prefixes:
- `fix:`
- `feat:`
- `docs:`
- `test:`
- `chore:`

## High-risk areas

Treat these as sensitive:
- `lib/install.sh`
- `lib/uninstall.sh`
- `.claude/settings.json` merge behavior
- manifest read/write semantics
- `templates/github-workflow.yml` required check names

Changes touching these should include regression tests.
