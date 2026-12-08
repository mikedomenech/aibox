---
title: Filesystem isolation
sources: [lib/common.sh, lib/setup.sh, tests/test_isolation.bats]
updated: 2026-12-08
---

# Filesystem isolation

## Lima: isolation by construction

`_setup_lima` generates a Lima YAML whose only mount is the project, at `/workspace`
(virtiofs, writable). The host is never visible, so no further work is needed.
`check_fs_isolation` returns success immediately for Lima. Host-run files in the project are
still protected; see [host-protection](host-protection.md).

## OrbStack: isolation by hiding

OrbStack mounts the **entire host** into every machine: at `/mnt/mac`, and also at the native
paths `/Users`, `/Volumes`, `/Applications`, `/Library` and `/private`. These are listed in
`AIBOX_HOST_MOUNTS` in `lib/common.sh`. It re-creates those mounts **on every boot, after
`/etc/fstab` runs**.

### One-time setup (`_setup_orbstack`)

- Create user `agent` (groups `video,staff`) and remove it from `sudo` and `admin`.
- Add a persistent fstab **bind mount**: `/mnt/mac<project>` → `/workspace`. That is the only fstab entry.
- Create `/home/agent/.claude` as a plain directory (mode 700) on the VM's disk.
- It does **not** run `apply_fs_isolation`. `cmd_setup` calls `_secure_vm` right after provisioning, and hiding the host earlier would block attaching the history folder (which would force a restart).

### Every start and exec (`apply_fs_isolation vm project history_src`, idempotent)

Order matters:

1. Remove fstab lines left by older aibox versions: the `tmpfs` overlays (they never worked) and the **read-write bind of the whole host `~/.claude`**.
2. Bind `/workspace` out of `/mnt/mac` **before** hiding it.
3. Make sure `~/.claude` is VM-local: lazily unmount the old bind of the whole host `~/.claude` (older VMs), then `install -d` it, owned by `agent`, mode 700.
4. **History**: bind `history_src` (a host path) onto `/home/agent/.claude/projects`. `/var/lib/aibox/history-src` records what's bound, and nothing is redone when it already matches, so a running session isn't disturbed. If a (re)bind is needed but `/mnt/mac` is already hidden, the host path is unreachable: the script **exits 42**. `_secure_vm` then restarts the VM (`orb stop` + `orb start`) and re-applies. On a fresh boot `/mnt/mac` is visible again. This happens once, when upgrading a running VM.
5. Bind `/mnt/mac` at `/var/lib/aibox/host` (root-only, made private) if it isn't already; exit 42 if the host is already hidden. This handle lets [worktrees](worktrees.md) be mirror-mounted later without a restart.
6. For each host mount point whose top mount isn't already tmpfs, mount `tmpfs -o size=1M,mode=000` over it.
7. Recreate `/Users/<host user>/.claude` as a symlink to `/home/agent/.claude` on the `/Users` tmpfs, with the dirs set to mode `111` (traversable, not listable). This makes host absolute paths stored in Claude's config, such as plugin paths in `installed_plugins.json`, resolve inside the VM.

`~/.claude` is then filled by `sync_claude_config` on start. See [authentication](authentication.md).

### Verification (`check_fs_isolation`)

This runs as `agent`. It fails if `ls` succeeds on any host mount point or on the host handle (`/var/lib/aibox/host`), **or if
`/home/agent/.claude` is a mountpoint**, meaning the host dir is bound again. `_secure_vm` exits
3 on failure. `exec` re-secures first.

## Why not fstab for the tmpfs overlays?

That was tried and it silently failed: OrbStack mounts the host after fstab runs, on top of the
tmpfs. The fix in PR #11 moved hiding into a runtime step that is re-run on every start and exec.
See [decisions](decisions.md).

## Why not share `~/.claude`?

Older versions bind-mounted the host's `~/.claude` read-write for history and `--resume`. That let
the agent edit the host's `settings.json`, whose hooks run on the Mac. See
[host-protection](host-protection.md).

## Conversation history (`history_src`)

`_secure_vm` chooses the history source:

- Default: **`prepare_history_dir`** → `~/.aibox-data/history/<vm>/` (`AIBOX_DATA_DIR` overrides the root). The host never reads this folder (it's outside `~/.claude`), so agent writes there are inert. On first creation (mode 700) it copies the host's `~/.claude/projects/-workspace*` dirs. Those are the VM's sessions and memory from before, since the VM's cwd is `/workspace/…`. It never re-seeds, and it survives `teardown` (which prints the path).
- `claude.share_history: true`: the host's `~/.claude/projects` itself. The agent can then write transcripts and auto-memory that host sessions read.
- Lima: no history bind. It lives on the VM's disk and is lost on teardown.

Cross-environment `--resume` (a VM session resumed on the Mac or the reverse) never really worked. Claude keys history by cwd, and the VM sees `/workspace`, not `/Users/…`.

## Changing this code

- Adding a host path: append it to `AIBOX_HOST_MOUNTS`. Both apply and check pick it up.
- The strings are built for `bash -c` inside `orb run ... sudo`. Escape `$` (`\${m}`) for anything that must expand **inside** the VM.
- Test both cases: a fresh VM, and a VM that OrbStack restarted (`orb stop` then `orb start`, then `aibox exec ls /Users` and `aibox exec mountpoint /home/agent/.claude`).
- Upgrading an existing VM: the first `start` lazily unmounts the old `~/.claude` bind. A Claude session running in the VM at that moment keeps the old mount until it exits, so restart it.
