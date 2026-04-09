# Security Policy

## Supported versions

Security fixes are applied to the default branch first.
For now, only the latest code on the default branch is supported.
If tagged releases are added, this section should be updated with a
version support matrix.

## Reporting vulnerabilities

If you find a vulnerability in **secrets-guard itself** (not in a target
repo being scanned, and not in the detection engines gitleaks /
trufflehog / pre-commit which have their own policies), please report
privately:

- Email: anand.sharma1@gmail.com
- Subject: `[secrets-guard security]`

Please include:
- A description of the issue
- Steps to reproduce
- Affected version (commit SHA)
- Suggested fix, if you have one

False positives, missing rules, and tuning requests should be filed as
public GitHub issues — not as security reports.

## In scope

- Privilege escalation via the installer
- Arbitrary file write outside the target repo
- Shell injection via target repo path, settings.json content, CLI args,
  or manifest contents
- Hook scripts that fail-closed in ways that enable secret exfiltration
- Information leakage in log output or manifest files
- Integrity-check bypass in uninstall

## Out of scope

- Vulnerabilities in gitleaks, trufflehog, pre-commit, or jq — report
  those to their upstream projects.
- Regex false positives or missing detection patterns — file a public
  issue.
- Issues that require an attacker to already have write access to your
  local `.claude/settings.json` or `.gitleaks.toml`.
- Bypasses of local guardrails via `git commit --no-verify` or Bash
  heredoc writes — these are documented limitations, addressed by
  layer 4 (branch protection + required CI checks).

## Disclosure

We will acknowledge reports within 7 days and aim to ship a fix within
30 days for critical issues. Please give reasonable time before public
disclosure.
