---
title: Claude authentication and config in the VM
sources: [lib/start.sh, lib/exec.sh, lib/init.sh]
updated: 2026-12-06
---

# Claude authentication and config in the VM

## The problem

On macOS, Claude Code stores OAuth tokens in the **Keychain**. Inside the Linux VM there is no
Keychain and no browser, so `claude login` can't work there. The VM also needs your Claude Code
config (settings, plugins, MCP servers), but it must not be able to **change** the host's copy
(see [host-protection](host-protection.md)).

## `_sync_claude_credentials` (in `lib/start.sh`)

This runs on `setup` and on every `start`, for both runtimes:

1. **`sync_claude_config`** tars the host `~/.claude` and sends it over stdin, then untars it into the VM's own `/home/agent/.claude` (`--no-same-owner`, then `chown agent`). It excludes `AIBOX_CLAUDE_SYNC_EXCLUDES`: `projects` (history), `.credentials.json`, and runtime dirs such as `file-history`, `shell-snapshots`, `todos`, `debug`, `statsig`, `telemetry`, `ide`, `session-env` and `paste-cache`. The copy is **one-way**: VM changes are overwritten on the next start and never reach the host. Files deleted on the host aren't deleted in the VM.
2. `security find-generic-password -s "Claude Code-credentials" -a "$(whoami)" -w` reads the token JSON. It includes MCP OAuth logins.
3. **`_write_vm_claude_credentials`** pipes it over stdin to `/home/agent/.claude/.credentials.json` in the VM (umask 077, owner `agent`, mode 600). **No host file is written.** Then it sets `AIBOX_CLAUDE_SYNCED=1`, which suppresses the "ANTHROPIC_API_KEY not set" warning.
4. If the host has a `~/.claude/.credentials.json` containing `accessToken` (written by older aibox with mode 644), it `chmod 600`s it and warns you to delete it. It doesn't delete it.
5. It copies host `~/.claude.json` (onboarding state, MCP config) into `/home/agent/.claude.json` with mode 600, rewriting `"installMethod"` to `"npm"`.

Lima now gets the OAuth token too, because nothing depends on a shared `~/.claude` anymore
**(untested on Lima)**.

### History

- PR #11: on a cold start the sync used to be called without a VM name, which ran `orb run -m ""` against OrbStack's default machine. Always pass `vm_name` and `runtime`.
- 2026-12-04: the host `~/.claude` stopped being bind-mounted, the token stopped being written to the host, and the config became a one-way copy.
- 2026-12-06: history (`projects/`) is bound from `~/.aibox-data/history/<vm>` so `/resume` and memory survive teardown. See [filesystem-isolation](filesystem-isolation.md).

## Diagnostics: `_check_claude_auth` (in `lib/exec.sh`)

It runs only when the exec command is `claude`.

- **pre**: checks for `sudo test -s /home/agent/.claude/.credentials.json` in the VM, then a pass-through `ANTHROPIC_API_KEY`, then a key in the env file, then a static key. If none are found it prints fix-it steps.
- **post** (only if `claude` exited non-zero): checks as `agent` with `test -s` on the creds file (it never reads the token out), then `$ANTHROPIC_API_KEY` in a login shell.

## Token refresh

The token sync is a one-shot copy per `start`. If Claude refreshes the token inside the VM, the
refreshed token stays in the VM. The next `start` overwrites it with the Keychain copy. If the
OAuth server rotates refresh tokens, that can leave one side with a stale token **(unverified)**.
Fix it with `claude login` on the host, then `aibox start`.
