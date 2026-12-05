---
title: Filesystem isolation
sources: [lib/common.sh, lib/setup.sh, tests/test_isolation.bats]
updated: 2026-12-04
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
- Run `apply_fs_isolation`.

### Every start and exec (`apply_fs_isolation vm project share_history`, idempotent)

Order matters:

1. Remove fstab lines left by older aibox versions: the `tmpfs` overlays (they never worked) and the **read-write bind of the whole host `~/.claude`**.
2. Bind `/workspace` out of `/mnt/mac` **before** hiding it.
3. Make sure `~/.claude` is VM-local: lazily unmount `/home/agent/.claude/projects` (unless sharing history) and `/home/agent/.claude` if they're mountpoints. These are older VMs, whose fstab re-binds the host dir on boot. Then `install -d` it, owned by `agent`, mode 700. With `share_history=true` (`claude.share_history`), bind the host's `~/.claude/projects` onto `/home/agent/.claude/projects`.
4. For each host mount point whose top mount isn't already tmpfs, mount `tmpfs -o size=1M,mode=000` over it.
5. Recreate `/Users/<host user>/.claude` as a symlink to `/home/agent/.claude` on the `/Users` tmpfs, with the dirs set to mode `111` (traversable, not listable). This makes host absolute paths stored in Claude's config, such as plugin paths in `installed_plugins.json`, resolve inside the VM.

`~/.claude` is then filled by `sync_claude_config` on start. See [authentication](authentication.md).

### Verification (`check_fs_isolation`)

This runs as `agent`. It fails if `ls` succeeds on any host mount point, **or if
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

## Changing this code

- Adding a host path: append it to `AIBOX_HOST_MOUNTS`. Both apply and check pick it up.
- The strings are built for `bash -c` inside `orb run ... sudo`. Escape `$` (`\${m}`) for anything that must expand **inside** the VM.
- Test both cases: a fresh VM, and a VM that OrbStack restarted (`orb stop` then `orb start`, then `aibox exec ls /Users` and `aibox exec mountpoint /home/agent/.claude`).
- Upgrading an existing VM: the first `start` lazily unmounts the old `~/.claude` bind. A Claude session running in the VM at that moment keeps the old mount until it exits, so restart it.
