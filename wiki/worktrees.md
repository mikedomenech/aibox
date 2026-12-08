---
title: Git worktrees and workspace folders
sources: [lib/common.sh, lib/protect.sh, lib/start.sh, lib/exec.sh, lib/setup.sh, bin/aibox, tests/test_worktree.bats]
updated: 2026-12-08
---

> **2026-12-08 hardening, as it affects worktrees.** (1) Config registration: a worktree's own `aibox.yaml` is accepted when it is identical to the registered one; if the branch changes it, run `aibox trust-config` in the worktree. A folder-level config above the worktrees is one file, so nothing changes there. (2) Pinning: inside the VM, a worktree's folder and the folders above its `.git` file's targets can't be renamed or removed. Remove worktrees on the Mac. (3) `teardown` run from a worktree now says the VM is shared. See [host-protection](host-protection.md).

# Git worktrees and workspace folders

## The problem

A linked worktree (`git worktree add`) has a `.git` **file** holding an absolute host path:
`gitdir: /Users/me/repo/.git/worktrees/feat`. That admin dir's `commondir` points back to
`/Users/me/repo/.git`. Inside the VM only `/workspace` exists and the host is hidden, so before
this change every git command in a worktree failed, and each worktree path got its own VM (the VM
name hashes the path).

## The fix: mirror host paths into the VM (OrbStack)

1. **Root-only host handle.** `apply_fs_isolation` binds `/mnt/mac` at `/var/lib/aibox/host`
   *before* hiding the host, then `mount --make-private`s it. `/var/lib/aibox` is mode 700 root, so
   `agent` can't traverse it; `check_fs_isolation` verifies `ls` on it fails. Private matters:
   OrbStack's mounts are shared, so a plain bind joins `/mnt/mac`'s peer group and the tmpfs that
   hides `/mnt/mac` would land on the handle too. If the handle is missing after the host is hidden
   (a VM secured by an older aibox), the script exits 42 and `_secure_vm` restarts the VM once.
2. **Mirror mounts.** `apply_worktree_mounts` (`_WORKTREE_MOUNT_SCRIPT`) bind-mounts each path from
   `project_mirrors` at the **same path** inside the VM, sourced from the handle. It runs under
   `flock`, so concurrent `aibox exec` calls are safe, and it's idempotent. Parent dirs inside the
   hidden host trees are made mode 111 (traversable, not listable), re-applied every time.
   `/var/lib/aibox/mirrors` records what's mounted; mirrors whose host path is gone (removed
   worktrees) are unmounted on the next run. `_secure_vm` and every `exec` call it, so a new
   worktree is mounted on demand with no restart.
3. **Protection on every root.** A read-only bind covers one mount point, so the same file
   reached through `/workspace` and through a mirror needs protecting twice. `apply_project_protection`
   passes `/workspace` plus the mirrors as roots; see [host-protection](host-protection.md).

## Two ways to use it

**Per-repo (default, `aibox.yaml` in the repo).** `worktree_info` detects that the project is a
linked worktree. `get_vm_name` then uses the main checkout's path, so all worktrees of a repo
share one VM; `setup` from a worktree binds the main checkout at `/workspace`. `project_mirrors`
returns the common `.git` dir and the worktree; `vm_workdir` starts commands in the worktree's own
path. Several worktrees can run agents at once.

**Workspace folder (`aibox.yaml` in a parent folder holding several repos).** `project_mirrors`
returns the project itself, so any worktree kept *inside* it (e.g. `.worktrees/<repo>/<branch>`)
resolves its absolute pointers through the mirror while commands still run under `/workspace`
(Claude history keys stay `-workspace…`). Worktrees whose repo is outside the folder don't work,
which is the point when you want to keep a repo (like aibox itself) out of the agent's reach.

## Finding the config from a subfolder

`bin/aibox` → `_enter_config_dir` walks up from the current directory to the nearest
`aibox.yaml` (like git and `.git`) for every command except `init`, `cd`s there, and exports
`AIBOX_CALLER_DIR`. `vm_workdir` appends the caller's position inside the project, so
`cd repo/sub && aibox exec claude` starts the agent in `/workspace/sub`. `--config` disables the
walk.

## Limits

- **OrbStack only.** Lima's mounts are fixed in the VM's YAML, so `require_worktree_runtime`
  refuses to run from a linked worktree on Lima.
- Bare-repo worktrees aren't detected (`worktree_info` requires a `.git` common dir) and behave as
  plain folders (git won't work inside the VM).
- The agent can see every mirrored worktree, not only the one it was started in. They're the same
  repo, so this is by design.
- `git worktree prune` inside the VM sees unmounted worktrees as missing. git only prunes entries
  older than `gc.worktreePruneExpire` (3 months by default), but create and remove worktrees on the
  Mac, not in the VM.
- `.git/config` stays read-only, so `git push -u` fails; use `git push origin HEAD`.

## Testing

`tests/test_worktree.bats` covers detection, VM naming, mirrors, workdir and the config walk
without a VM. On 2026-12-08 the VM behavior was exercised by hand on OrbStack: commits from a
worktree, two worktree sessions at once, removed-worktree cleanup, recovery after `orb stop`/`start`,
the exit-42 upgrade path, and that `agent` can't list the handle, `/Users`, mirror parents, or
write hooks/config/settings through `/workspace` or a mirror.
