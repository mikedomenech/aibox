---
title: GitHub access
sources: [lib/github.sh, lib/exec.sh, lib/start.sh, lib/setup.sh, tests/test_github.bats]
updated: 2026-12-08
---

# GitHub access for the agent

The VM has no SSH keys. git uses HTTPS with `gh` as the credential helper. Provisioning sets
`credential.https://github.com.helper '!/usr/bin/gh auth git-credential'` for `agent`, and the same
for gist. `gh` picks up the token from `GH_TOKEN`.

## Two ways to supply the token

1. **A scoped token in `.aibox-env`** (recommended): `GH_TOKEN=...`, a fine-grained PAT limited to the repos the agent should touch. It is written to `/etc/profile.d/aibox-env.sh` at start and passed through `ORBENV` at exec.
2. **`github.use_host_token: true`** (OrbStack only). On every `exec`, aibox runs `gh auth token` on the host and passes `GH_TOKEN` only in the environment of the `orb` command, plus `ORBENV`. The token is never written to disk in the VM and never goes stale. The trade-off is that the agent gets **your full GitHub access**. Because this key is so powerful, it matters which `aibox.yaml` is read: `exec` refuses a config the VM wasn't set up with (`require_registered_config`, see [host-protection](host-protection.md)), so the agent can't switch it on with its own file. With this on, `_inject_env_vars` **skips** `GH_TOKEN`/`GITHUB_TOKEN` lines from `.aibox-env`, so the host token wins.

## Validation

`check_github_token` runs on setup and start. `github_effective_token` picks the token in this
order: host token if opted in, then `.aibox-env` `GH_TOKEN|GITHUB_TOKEN`, then pass-through env.
`github_token_status` calls `GET https://api.github.com/user`. The token is passed **on stdin as a
header file** (`-H @-`), never on the command line, so it doesn't show up in `ps`.

- 200 → `✓ GitHub token valid`
- 401 → warn (expired or revoked)
- anything else → warn that the token couldn't be verified

All of these are warnings, never failures. If no token is configured, nothing is printed.

## git config is read-only in the VM

With `protect.git` (the default), `.git/config` and hooks are read-only inside the VM. See [host-protection](host-protection.md). Commits, fetches and plain pushes work. Anything that writes repo config fails: `git push -u`, `git remote add`, tracking branches, `gh pr checkout`. Use `git push origin HEAD`. Global git config (`~/.gitconfig` in the VM, where the gh credential helper lives) is unaffected.
