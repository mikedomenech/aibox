---
title: Filesystem isolation
sources: [lib/common.sh, lib/setup.sh, tests/test_isolation.bats]
updated: 2026-12-04
---

# Filesystem isolation

## Lima: isolation by construction

`_setup_lima` generates a Lima YAML whose only mount is the project, at `/workspace`
(virtiofs, writable). The host is never visible, so no further work is needed.
`check_fs_isolation` returns success immediately for Lima.

## OrbStack: isolation by hiding

OrbStack mounts the **entire host** into every machine: at `/mnt/mac`, and also at the native
paths `/Users`, `/Volumes`, `/Applications`, `/Library` and `/private`. These are listed in
`AIBOX_HOST_MOUNTS` in `lib/common.sh`. It re-creates those mounts **on every boot, after
`/etc/fstab` runs**.

### One-time setup (`_setup_orbstack`)

- Create user `agent` (groups `video,staff`) and remove it from `sudo` and `admin`.
- Add persistent **bind mounts** to fstab: `/mnt/mac<project>` → `/workspace` and `/mnt/mac/Users/<host user>/.claude` → `/home/agent/.claude`.
- Run `apply_fs_isolation`.

### Every start and exec (`apply_fs_isolation`, idempotent)

Order matters:

1. Remove any `tmpfs` fstab lines left by older aibox versions. They never worked.
2. Bind `/workspace` and `/home/agent/.claude` out of `/mnt/mac` **before** hiding it.
3. For each host mount point whose top mount isn't already tmpfs, mount `tmpfs -o size=1M,mode=000` over it.
4. Recreate `/Users/<host user>/.claude` as a symlink to `/home/agent/.claude` on the `/Users` tmpfs, with the dirs set to mode `111` (traversable, not listable). This makes host absolute paths stored in Claude's config, such as plugin paths in `installed_plugins.json`, resolve inside the VM.

### Verification (`check_fs_isolation`)

This runs as `agent` and fails if `ls` succeeds on any host mount point. `_secure_vm` exits 3 on
failure.

## Why not fstab for the tmpfs overlays?

That was tried and it silently failed: OrbStack mounts the host after fstab runs, on top of the
tmpfs. The fix in PR #11 moved hiding into a runtime step that is re-run on every start and exec.
See [decisions](decisions.md).

## Changing this code

- Adding a host path: append it to `AIBOX_HOST_MOUNTS`. Both apply and check pick it up.
- The strings are built for `bash -c` inside `orb run ... sudo`. Escape `$` (`\${m}`) for anything that must expand **inside** the VM.
- Test both cases: a fresh VM, and a VM that OrbStack restarted (`orb stop` then `orb start`, then `aibox exec ls /Users`).
