---
title: Gotchas and known issues
sources: [lib/common.sh, lib/network.sh, lib/start.sh, lib/config.sh, lib/exec.sh, install.sh, templates/network-defaults.yaml]
updated: 2026-12-04
---

# Gotchas and known issues

These are traps found while reading the code. Fix them or note them, and remove an entry when it
is fixed.

## Security-relevant

- **IPv6 egress isn't default-denied.** `apply_network_rules` adds DROP rules only via `iptables`. `ip6tables` only gets host-service ACCEPTs. If the VM has a routable IPv6 path, the allowlist can be bypassed. **(unverified whether OrbStack/Lima VMs have IPv6 egress)**
- **DNS to any resolver is allowed**, which makes DNS tunneling possible.
- **IP-based allowlist.** Hosts on shared CDNs bring along everyone on the same IPs.
- **`~/.claude/.credentials.json` is written on the host with mode 644** by `_sync_claude_credentials`. This is the Keychain secret, now in a world-readable file. It's needed for the bind mount, but `600` might work because the `agent` uid differs **(unverified)**.
- **OrbStack root can unmount the overlays.** Never give `agent` sudo. Provisioning and `post_install` run as the default sudo-capable user, by design.

## Behavior surprises

- **The VM name comes only from the directory basename.** `~/a/web` and `~/b/web` both map to `aibox-web`.
- **`exec --config` must come before the command.** `aibox exec ls --config x` passes `--config` to `ls`.
- **Network IPs are resolved on the host at `start`.** If a CDN IP rotates mid-session, connections fail until the next `aibox start`. The README says "setup time", which is outdated.
- **`templates/network-defaults.yaml` is dead.** The real list is in `lib/network.sh`. See [network-isolation](network-isolation.md).
- **`env.static` doesn't reach non-login `exec` commands** on OrbStack **(unverified)**. See [environment-variables](environment-variables.md).
- **`.aibox-env` values aren't quoted** when written to profile.d, so spaces or `$` break things.
- **OrbStack ignores `resources.*`.** It validates them but doesn't apply them.
- **The installed copy (`~/.aibox`) is a snapshot.** Re-run `./install.sh` after changes, or you'll be testing old code.
- **`install.sh` and `init --preset` use BSD `sed -i ''`**, so they're macOS only. That's fine for users but breaks when run on Linux.
- **Validation runs only in `setup`.** Errors added to `aibox.yaml` later surface only as odd behavior.
- **`stop` exits 1 when the VM is already stopped.**

## Shell-scripting traps in this codebase

- `vm_exists`/`vm_is_running` use `grep >/dev/null`, not `grep -q`, to avoid SIGPIPE under `pipefail`. Keep that.
- Strings sent to `orb run … bash -c "…"` are double-quoted on the host. Escape `$` for VM-side expansion.
- Bash 3.2 (stock macOS): no associative arrays, no `${var,,}`, no `mapfile`.
- `((errors++))` returns 1 when `errors` is 0. It's fine inside `validate_config` because `set -e` doesn't apply in that context, but be careful copying it elsewhere.
