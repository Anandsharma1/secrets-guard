# Tuning Playbook

How to handle false positives and extend detection.

## Where to edit

`.gitleaks.toml` at the target repo root. secrets-guard installs a
starter file; you own it after install.

## Allowlist by path

```toml
[allowlist]
paths = [
  '''(?i)tests?/fixtures/.*''',
  '''docs/examples/.*''',
  '''\.gitleaks\.toml$''',
]
```

Paths use Go regex (RE2). Anchor with `$` for filename endings.

## Allowlist by content pattern

```toml
[allowlist]
regexes = [
  '''\bmy-specific-dummy-token\b''',
  '''["'=]demo_key_xyz["'=]''',
]
```

**Use narrow, anchored patterns.** Avoid unbounded wildcards — broad
regex allowlists cause silent false negatives where real secrets slip
through.

Bad:
```toml
regexes = ['''my-*-key''']      # matches "my-real-prod-key"!
```

Good:
```toml
regexes = ['''\bmy-(test|example|demo)-key\b''']
```

## Allowlist a specific historical commit

If a key was leaked but already rotated, allowlist the commit so scan
isn't noisy:

```toml
[allowlist]
commits = ["abc123def456..."]
```

Rotate first, then allowlist. Never the other way around.

## Add a custom rule

Append to `.gitleaks.toml` (or inline in the extends chain):

```toml
[[rules]]
id = "my-service-api-key"
description = "MyService API key"
regex = '''mysvc_[A-Za-z0-9]{32}'''
keywords = ["mysvc_"]
```

**Use fixed-length or bounded regexes.** `.{32,}` with no upper bound
matches long random strings; prefer `{32}` or `{32,64}`.

## Disable a specific default rule

```toml
[extend]
useDefault = true
disabledRules = ["generic-api-key"]
```

The gitleaks rule IDs are visible in scan output. Use sparingly — each
disabled rule is a detection gap.

## Warn-only Claude hook

Edit `.claude/hooks/block-secrets.sh` in the target repo and change the
final `exit 2` to `exit 0`. You'll still see the warning, but Claude
won't be blocked.

Not recommended — but available if a specific workflow needs it.

## Emergency bypass (one commit)

```bash
git commit --no-verify -m "EMERGENCY: bypassing secret scan because ..."
```

This is **documented and expected** — the hook is a guardrail, not a
hard gate. The layer-3 CI job catches real live secrets regardless.
If you bypass, audit the diff manually and rotate anything that slipped.

## Tuning workflow

1. Run the scanner: `secrets-guard scan <repo>` or commit and observe.
2. Categorize each finding: real leak / false positive / example file.
3. Real leak: **rotate, remove from history, allowlist commit if needed**.
4. False positive: add narrow regex or path allowlist.
5. Example file: add path allowlist (`*.example`, `*.sample`).
6. Re-run scan to verify clean.

Every allowlist entry should have a comment explaining *why* it's safe.
