# GitHub Branch Protection Setup

secrets-guard layers 1-3 are **guardrails**. Layer 4 — GitHub branch
protection with required status checks — is the **enforcement** layer.
You configure it once per repo.

## Why this matters

Without branch protection, anyone with push access can:
- `git commit --no-verify` (bypass pre-commit gitleaks)
- Force-push over CI failures
- Merge a PR with a failing secret-scan job

With branch protection + required `secret-scan` checks, **the PR can't
merge** until both CI jobs pass. Secrets don't land on `main`.

## Option 1: Configure via GitHub UI

1. `https://github.com/<owner>/<repo>/settings/branches`
2. **Add rule** → Branch name pattern: `main` (or your default)
3. Enable:
   - ✅ **Require a pull request before merging**
   - ✅ **Require status checks to pass before merging**
   - ✅ **Require branches to be up to date before merging**
4. Add required status checks:
   - `secret-scan / trufflehog-verified`
   - `secret-scan / gitleaks-scan`
5. Optionally also enable:
   - ✅ **Require conversation resolution before merging**
   - ✅ **Do not allow bypassing the above settings**
   - ✅ **Restrict who can push to matching branches**
6. Click **Create** or **Save changes**

## Option 2: Configure via `gh` CLI

```bash
# Require PRs, status checks, and both secret-scan jobs on main
gh api -X PUT "repos/<owner>/<repo>/branches/main/protection" \
  -f "required_status_checks[strict]=true" \
  -F "required_status_checks[contexts][]=secret-scan / trufflehog-verified" \
  -F "required_status_checks[contexts][]=secret-scan / gitleaks-scan" \
  -F "enforce_admins=true" \
  -f "required_pull_request_reviews[dismiss_stale_reviews]=true" \
  -F "required_pull_request_reviews[required_approving_review_count]=1" \
  -f "restrictions=null"
```

Adjust `required_approving_review_count` as desired.

## Option 3: Configure via Terraform / infra-as-code

```hcl
resource "github_branch_protection" "main" {
  repository_id = github_repository.repo.node_id
  pattern       = "main"
  required_status_checks {
    strict   = true
    contexts = [
      "secret-scan / trufflehog-verified",
      "secret-scan / gitleaks-scan",
    ]
  }
  enforce_admins = true
}
```

## Verify with secrets-guard

```bash
secrets-guard check-branch-protection <owner>/<repo>
```

Output on a correctly protected repo:
```
Repository: myuser/my-repo
Branch:     main

[secrets-guard] branch 'main' is protected; secret-scan check is required
  required: secret-scan / trufflehog-verified
  required: secret-scan / gitleaks-scan
```

Exit codes:
- `0` — protected correctly
- `5` — policy violation (no protection, or secret-scan not required)

## One-time setup per repo

Protection rules live on GitHub, not in the repo. You can't `install`
this via file copy. Set it up once per repo; verify continuously via
`check-branch-protection` in CI or periodic scripts.

## Admin override — a note

"Include administrators" (UI) / `enforce_admins=true` (API) is
**recommended**. Without it, repo admins can merge through failing
checks. With it, even admins can't — which is what you want for a
layered defense system.

## If you don't own the repo

If you're a contributor not an admin, you can't configure branch
protection. But you can:
- Open an issue / PR asking the maintainer to enable it
- Link them to this doc

## Troubleshooting

**"has_secret_scan_check: false" but I set up required checks**

Check the exact job name. The workflow file ships with:
- Job name `trufflehog-verified` with `name: trufflehog (verified)`
- Job name `gitleaks-scan` with `name: gitleaks (unverified)`

GitHub uses `<workflow-name> / <job-name>` for the status check
context. Verify with `gh api repos/<owner>/<repo>/branches/main/protection`
and check that `required_status_checks.contexts` contains strings
matching `secret-scan`.

**"gh not authenticated"**

Run `gh auth login`. secrets-guard can't configure auth for you.
