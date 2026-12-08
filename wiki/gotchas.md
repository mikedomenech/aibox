---
title: Gotchas and known issues
sources: [lib/common.sh, lib/network.sh, lib/start.sh, lib/config.sh, lib/exec.sh, lib/protect.sh, install.sh]
updated: 2026-12-08
---

# Gotchas and known issues

These are traps found while reading the code. Fix them or note them, and remove an entry when it
is fixed. The fixed list at the bottom keeps the history.

## Security-relevant (open)

- **DNS to any resolver is allowed**, which makes DNS tunneling possible.
- **IP-based allowlist.** Hosts on shared CDNs bring along everyone on the same IPs.
- **OrbStack root can unmount the overlays and read-only binds.** Never give `agent` sudo. Provisioning and `post_install` run as the default sudo-capable user, by design.
- **A planted `.mcp.json` can widen the network allowlist** on the next `start`. See [host-protection](host-protection.md).
- **Files created mid-session** (new repos, new `.claude/settings.json`) aren't protected until the next `exec` or `start`.

## Behavior surprises

- **The VM name is `aibox-<dir>-<8 hex>`**, where the hex is a `cksum` of the absolute path. Moving or renaming the project directory means a new VM, so run `setup` again. VMs created by older versions without the suffix keep being used (`get_vm_name` with a runtime argument). `teardown` then `setup` migrates them.
- **git commands that write `.git/config` fail inside the VM** (`push -u`, `remote add`, tracking branches). That's from `protect.git`.
- **VM-side changes to Claude config don't stick.** `~/.claude` in the VM is re-copied from the host on every `start`. History and memory are the exception: they persist in `~/.aibox-data/history/<vm>`.
- **The first `start` after upgrading restarts a running VM** to attach the history folder. Run it from the Mac, not from a session inside the VM.
- **The history folder is keyed by VM name.** A new VM name (the project moved, or a legacy name replaced by the hashed one) starts a new folder, seeded from the host's `-workspace*` history. Copy the old folder over to keep VM-era sessions.
- **`exec --config` must come before the command.** `aibox exec ls --config x` passes `--config` to `ls`.
- **Network IPs are resolved on the host at `start`.** If a CDN IP rotates mid-session, connections fail until the next `aibox start`. Only A records are used, so allowlisted hosts are reachable over IPv4 only.
- **`env.static` doesn't reach non-login `exec` commands** on OrbStack **(unverified)**. See [environment-variables](environment-variables.md).
- **`.aibox-env` values aren't quoted** when written to profile.d, so spaces or `$` break things.
- **OrbStack ignores `resources.*`.** It validates them but doesn't apply them.
- **The installed copy (`~/.aibox`) is a snapshot.** Re-run `./install.sh` after changes. That is also a security feature, because running aibox from a repo the agent can edit means running agent-written code on the host. `start` warns about it.
- **`install.sh` and `init --preset` use BSD `sed -i ''`**, so they're macOS only.
- **Validation runs only in `setup`.**
- **`stop` exits 1 when the VM is already stopped.**

## Shell-scripting traps in this codebase

- VM lookups (`vm_exists`, `vm_is_running`) use `awk '$1 == name'`. awk reads all input, so there's no SIGPIPE under `pipefail` (as `grep -q` would cause), and the match is exact. The old `grep "^name"` was a prefix match.
- Strings sent to `orb run … bash -c "…"` are double-quoted on the host. Escape `$` for VM-side expansion. `_PROTECT_SCRIPT` is single-quoted and receives its values as positional args instead, which is safer.
- Bash 3.2 (stock macOS): no associative arrays, no `${var,,}`, no `mapfile`. An empty `"${arr[@]}"` is an unbound-variable error under `set -u`, so use `${arr[@]+"${arr[@]}"}`.
- `((errors++))` returns 1 when `errors` is 0. It's fine inside `validate_config` because `set -e` doesn't apply in that context.
- bats: a bare `! cmd` line doesn't fail a test. Write `! cmd || false`.
- OrbStack mounts use **shared propagation**. A bind of `/mnt/mac` joins its peer group, so later mounts on `/mnt/mac` (the hiding tmpfs) appear on the bind too. `mount --make-private` binds you need to keep. See [worktrees](worktrees.md).
- `findmnt -T` and `--mountpoint` list stacked mounts bottom-up. The effective one is the **last** line (`tail -1`).
- On OrbStack's virtiofs, `test -w` (access(2)) says a read-only bind mount is writable. Check mount flags instead.

## Fixed

- 2026-12-08: `setup`/`start` always failed with "Could not make .git and aibox config read-only" on OrbStack: the protection worked but its `test -w` check gave false alarms. It now checks mount flags. See [host-protection](host-protection.md).
- 2026-12-08: git didn't work in linked worktrees inside the VM, and each worktree got its own VM. See [worktrees](worktrees.md).

- 2026-12-04: IPv6 egress wasn't default-denied. Now ip6tables REJECT. See [network-isolation](network-isolation.md).
- 2026-12-04: The Claude token was written to host `~/.claude/.credentials.json` with mode 644. It is now VM-only.
- 2026-12-04: The host `~/.claude` was writable from the VM, which allowed hook injection on the host. It is now a one-way copy.
- 2026-12-04: `.git/config`/hooks, `aibox.yaml` and `.aibox-env` were writable from the VM, and exec exported `.aibox-env` into the host process (a `PATH` hijack). See [host-protection](host-protection.md).
- 2026-12-04: VM name collisions between same-named dirs. Prefix-matching VM lookups.
- 2026-12-04: `templates/network-defaults.yaml` was unused and had drifted. Deleted.
