---
title: Claude authentication in the VM
sources: [lib/start.sh, lib/exec.sh, lib/init.sh]
updated: 2026-12-04
---

# Claude authentication in the VM

## The problem

On macOS, Claude Code stores OAuth tokens in the **Keychain**. Inside the Linux VM there is no
Keychain and no browser, so `claude login` can't work there.

## The solution: `_sync_claude_credentials` (in `lib/start.sh`)

This runs on `setup` and on every `start`:

1. `security find-generic-password -s "Claude Code-credentials" -a "$(whoami)" -w` reads the token JSON.
2. It writes the JSON to **host** `~/.claude/.credentials.json` (mode `644`). That is the Linux fallback path Claude Code reads. Because `~/.claude` is bind-mounted to `/home/agent/.claude` on OrbStack, the VM sees it.
3. It sets `AIBOX_CLAUDE_SYNCED=1`, which suppresses the "ANTHROPIC_API_KEY not set" warning in `_inject_env_vars`.
4. It copies host `~/.claude.json` (onboarding state, MCP config) into `/home/agent/.claude.json`, rewriting `"installMethod"` to `"npm"`. This file sits outside `~/.claude`, so the bind mount doesn't cover it.

**Lima:** `~/.claude` isn't mounted, so OAuth doesn't reach the VM. Use `ANTHROPIC_API_KEY` via
`.aibox-env` or `env.pass_through`. Note that the Keychain extraction and host file write still run
on Lima: they aren't gated by runtime in current code.

### Bug fixed in PR #11

On a cold start, `_sync_claude_credentials` used to be called without a VM name. That ran
`orb run -m ""` against OrbStack's **default** machine, so the real VM never got its state file.
Always pass `vm_name` and `runtime`.

## Diagnostics: `_check_claude_auth` (in `lib/exec.sh`)

It runs only when the exec command is `claude`.

- **pre**: predicts from host-side config. It checks for the creds file (OrbStack), then a pass-through `ANTHROPIC_API_KEY`, then a key in `.aibox-env`, then a static key. If none are found it prints fix-it steps.
- **post** (only if `claude` exited non-zero): checks inside the VM for the creds file or `$ANTHROPIC_API_KEY` in a login shell. If none are found it prints an auth error hint.

The token sync is a one-shot copy. If the token refreshes on the host, run `aibox start` again to
re-sync. If Claude refreshes the token inside the VM, it writes back through the bind mount
**(unverified how the host Keychain copy reconciles)**.
