---
title: Gotchas and known issues
sources: [lib/common.sh, lib/network.sh, lib/start.sh, lib/config.sh, lib/exec.sh, lib/protect.sh, install.sh]
updated: 2026-12-08
---

# Gotchas and known issues

These are traps found while reading the code. Fix them or note them, and remove an entry when it
is fixed. The fixed list at the bottom keeps the history.

## Security-relevant (open)

- **DNS tunneling through the VM's resolver is possible.** Port 53 to other hosts is closed (it is open to any host only when the VM's resolvers can't be read).
- **IP-based allowlist.** Hosts on shared CDNs bring along everyone on the same IPs.
- **OrbStack root can unmount the overlays and read-only binds.** Never give `agent` sudo. Provisioning and `post_install` run as the default sudo-capable user, by design.
- **Files created mid-session** (new repos, new `.claude/settings.json`) aren't protected until the next `exec` or `start`.
- **Never write into `/home/agent` as root.** The agent can plant a symlink there, and root would write to (and `chown`) the target. Use `_write_agent_file`. See [authentication](authentication.md).
- **Between a VM boot and the next aibox command the host mounts are not hidden.** Nothing runs as `agent` in that window (boot lockdown), and the network is closed. Don't add anything that starts agent-owned processes at boot. See [filesystem-isolation](filesystem-isolation.md).
- **Hook-script protection is a heuristic.** It reads `"command"` strings in `.claude/settings*.json` and protects words that are project files. A hook that runs `make lint` or `npm run x` still runs agent-editable code.
- **The first `start` of a VM created before config registration trusts whatever `aibox.yaml` it finds.** Run it from the folder with your real config.

## Behavior surprises

- **The VM name is `aibox-<dir>-<8 hex>`**, where the hex is a `cksum` of the absolute path. Moving or renaming the project directory means a new VM, so run `setup` again. VMs created by older versions without the suffix keep being used (`get_vm_name` with a runtime argument). `teardown` then `setup` migrates them.
- **git commands that write `.git/config` fail inside the VM** (`push -u`, `remote add`, tracking branches). That's from `protect.git`.
- **Folders above protected files can't be renamed or deleted in the VM** (`.git`, `.claude`, a repo's folder, a worktree's folder), and `rename(2)` or hard links across those folders fail with `EXDEV`. `mv` copes by copying. That's pinning; see [host-protection](host-protection.md). Remove worktrees and repos on the Mac.
- **`ping` and other non-TCP/UDP traffic are blocked** in the VM (OUTPUT policy DROP).
- **"VM was set up with a different config file"**: you ran aibox where a different `aibox.yaml` is the nearest one, or you moved the config. If the file is yours, `aibox trust-config`.
- **`aibox start` asks about new `.mcp.json` servers.** In a script (no terminal) they stay blocked.
- **The agent user can't use `crontab`, `at` or `systemctl --user`.** That's the boot lockdown.
- **VM-side changes to Claude config don't stick.** `~/.claude` in the VM is re-copied from the host on every `start`. History and memory are the exception: they persist in `~/.aibox-data/history/<vm>`.
- **tar exclude patterns aren't anchored by default.** `--exclude ./cache` also drops `./plugins/cache`. `sync_claude_config` anchors them (`^./x` on bsdtar, `--anchored` on GNU tar).
- **The first `start` after upgrading restarts a running VM** to attach the history folder. Run it from the Mac, not from a session inside the VM.
- **The history folder is keyed by VM name.** A new VM name (the project moved, or a legacy name replaced by the hashed one) starts a new folder, seeded from the host's `-workspace*` history. Copy the old folder over to keep VM-era sessions.
- **`exec --config` must come before the command.** `aibox exec ls --config x` passes `--config` to `ls` (and no longer confuses the parent-folder lookup).
- **`github.com` returns one A record that rotates**, so the Mac (which builds the rules) and the VM can get different addresses and `github.com` is then unreachable until the next `start`. Seen in `test_network.bats` on 2026-12-08 **(open)**.
- **Network IPs are resolved on the host at `start`.** If a CDN IP rotates mid-session, connections fail until the next `aibox start`. Only A records are used, so allowlisted hosts are reachable over IPv4 only.
- **`env.static` doesn't reach non-login `exec` commands** on OrbStack **(unverified)**. See [environment-variables](environment-variables.md).
- **OrbStack ignores `resources.*`.** It validates them but doesn't apply them.
- **The installed copy (`~/.aibox`) is a snapshot.** Re-run `./install.sh` after changes. That is also a security feature, because running aibox from a repo the agent can edit means running agent-written code on the host. `start` warns about it.
- **`install.sh` and `init --preset` use BSD `sed -i ''`**, so they're macOS only.
- **Validation runs only in `setup`.**
- **`[[ "$x" -lt 1 ]]` evaluates `$x` as arithmetic**, so a config value like `a[$(cmd)]` runs `cmd`. Check `^[0-9]+$` first, as `validate_config` does.
- **`stop` exits 1 when the VM is already stopped.**

## Shell-scripting traps in this codebase

- VM lookups (`vm_exists`, `vm_is_running`) use `awk '$1 == name'`. awk reads all input, so there's no SIGPIPE under `pipefail` (as `grep -q` would cause), and the match is exact. The old `grep "^name"` was a prefix match.
- Strings sent to `orb run … bash -c "…"` are double-quoted on the host. Escape `$` for VM-side expansion. `_PROTECT_SCRIPT` is single-quoted and receives its values as positional args instead, which is safer.
- Bash 3.2 (stock macOS): no associative arrays, no `${var,,}`, no `mapfile`. An empty `"${arr[@]}"` is an unbound-variable error under `set -u`, so use `${arr[@]+"${arr[@]}"}`.
- `x=$(… | grep -o … | head -1)` exits the whole script when grep finds nothing (`pipefail` + `set -e`), with no message. Add `|| true`, or use awk.
- `((errors++))` returns 1 when `errors` is 0. It's fine inside `validate_config` because `set -e` doesn't apply in that context.
- bats: a bare `! cmd` line doesn't fail a test. Write `! cmd || false`.
- OrbStack mounts use **shared propagation**. A bind of `/mnt/mac` joins its peer group, so later mounts on `/mnt/mac` (the hiding tmpfs) appear on the bind too. `mount --make-private` binds you need to keep. See [worktrees](worktrees.md).
- A **self-bind of a directory inside a shared mount** (`mount --bind d d`) is itself shared with its own source. Mounts made under it are propagated back and stack a second copy on the same path. Make such binds private (`mount --make-rprivate d`) before mounting anything below them. See `pin_parents` in `lib/protect.sh`.
- `findmnt -T` and `--mountpoint` list stacked mounts bottom-up. The effective one is the **last** line (`tail -1`).
- On OrbStack's virtiofs, `test -w` (access(2)) says a read-only bind mount is writable. Check mount flags instead.

## Fixed

- 2026-12-08: the template's commented-out `host_services` example was parsed as active, opening ports 5432 and 3000 on the Mac to every VM. Comment lines are skipped now. See [configuration](configuration.md).
- 2026-12-08 (review hardening): root wrote through agent-planted symlinks in `/home/agent`; a planted `aibox.yaml` in a subfolder was used; read-only files could be swapped by renaming their folder; agent cron/linger jobs could run at boot before isolation; `history.jsonl`, sessions and other projects' entries were copied into the VM; `post_install` scripts and hook scripts were agent-writable; `.mcp.json` hosts were allowlisted without asking; env-file values ran as shell in profile.d; DNS port 53 was open to any host and the chain was flushed open during `start`; `--config` resolved paths against the caller's folder; non-numeric resource values passed validation; the `go` and `python` presets failed and `rust` was installed for the wrong user. See the log entry for that date.
- 2026-12-08: `setup`/`start` always failed with "Could not make .git and aibox config read-only" on OrbStack: the protection worked but its `test -w` check gave false alarms. It now checks mount flags. See [host-protection](host-protection.md).
- 2026-12-08: git didn't work in linked worktrees inside the VM, and each worktree got its own VM. See [worktrees](worktrees.md).

- 2026-12-04: IPv6 egress wasn't default-denied. Now ip6tables REJECT. See [network-isolation](network-isolation.md).
- 2026-12-04: The Claude token was written to host `~/.claude/.credentials.json` with mode 644. It is now VM-only.
- 2026-12-04: The host `~/.claude` was writable from the VM, which allowed hook injection on the host. It is now a one-way copy.
- 2026-12-04: `.git/config`/hooks, `aibox.yaml` and `.aibox-env` were writable from the VM, and exec exported `.aibox-env` into the host process (a `PATH` hijack). See [host-protection](host-protection.md).
- 2026-12-04: VM name collisions between same-named dirs. Prefix-matching VM lookups.
- 2026-12-04: `templates/network-defaults.yaml` was unused and had drifted. Deleted.
