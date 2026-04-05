# Threat Taxonomy

What secrets-guard detects and why.

## Covered by gitleaks defaults (150+ rules)

- **Cloud provider** — AWS access keys, GCP service-account JSON, Azure storage connection strings
- **Payment** — Stripe (live/test), PayPal, Square
- **Developer platforms** — GitHub PATs, GitLab tokens, Bitbucket app passwords, NPM tokens, PyPI tokens
- **Communication** — Slack webhook URLs, Slack tokens, Discord webhooks, Twilio SIDs
- **Email** — SendGrid, Mailgun, Mailchimp keys
- **Databases** — MongoDB connection strings with creds, PostgreSQL URLs, MySQL URLs with passwords
- **SSH/TLS** — private keys (RSA, DSA, EC, OpenSSH)
- **OAuth** — Google OAuth refresh tokens, Facebook access tokens

## Added by secrets-guard custom rules (`rules/custom.toml`)

- **Anthropic** — `sk-ant-api03-*` patterns + `ANTHROPIC_API_KEY=` env-var captures
- **OpenAI** — `sk-proj-*` project keys + `OPENAI_API_KEY=` env-var captures (defaults cover `sk-*` legacy keys)
- **Hugging Face** — `hf_*` tokens (34-char fixed length)
- **Azure OpenAI** — endpoint keys (32-char hex, env-var anchored)

## Out of scope (intentionally)

- **Passwords in documentation** — too noisy; rely on allowlist
- **Secrets in `.env.example`, `.sample` files** — explicitly allowlisted
- **Internal URLs or hostnames** — not secrets
- **UUIDs in test fixtures** — handled via path allowlist

## What each layer catches

| Layer | Catches | Misses |
|-------|---------|--------|
| 1. Claude PreToolUse | Secrets Claude writes via Edit\|Write | Bash heredoc writes; secrets Claude reads but doesn't write; non-Claude agents |
| 2. git pre-commit | Staged-file secrets, any language, any committer (cooperating) | `--no-verify` bypass; secrets committed via `git update-index` |
| 3. CI (TruffleHog verified) | **Live** credentials in pushed commits | Credentials that can't be verified (e.g., private keys, offline tokens) |
| 3. CI (gitleaks) | Regex-matched secrets, verified or not | Secrets rotated between commit and CI run |
| 4. Branch protection | Any PR/push that fails CI checks | Force-push to unprotected branches; admin override |

## Layer-by-layer recommended response

### Finding in layer 1 (Claude hook blocked)
Claude tried to write a secret. Remove it from the response, or if
false positive, add to `.gitleaks.toml` allowlist.

### Finding in layer 2 (pre-commit blocked)
Your commit is blocked. Remove the secret from the staged files and
re-commit. If false positive, allowlist it. **Do NOT `--no-verify`**
unless you're sure it's a false positive — CI will catch real secrets
on push anyway.

### Finding in layer 3 (CI job failed) — URGENT
A secret is on GitHub. Response:
1. **Rotate the credential NOW.** The secret is in repo history;
   assume it's compromised.
2. Revoke any sessions/access the old credential had.
3. Remove from git history (`git filter-repo` or archive+restart).
4. Audit your account for unauthorized use.

### Layer 4 (branch protection blocks merge)
Someone's PR would have landed a secret — the guard worked. Fix the
PR by rotating + removing the secret, then re-push.

## Threat model (what this tool defends against)

**In scope:** Accidental leaks by good-faith contributors — developer
pastes a key into code, forgets to remove before commit.

**Out of scope:** Malicious insider with repo write access. They can:
- `--no-verify` past local hooks
- Disable workflows via `.github/workflows/` edit
- Force-push to unprotected branches

Branch protection + required reviews + required status checks raise
the bar considerably, but no scanner defends against an attacker with
admin rights.
