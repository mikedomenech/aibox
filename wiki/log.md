---
title: Wiki log
sources: []
updated: 2026-12-08
---

# Wiki log

This log is append-only, newest entry first. Each entry has the date, what changed in the code or
the wiki, and the pages touched.

## 2026-12-08: git worktrees and workspace folders (feat/worktree-support)

- Code: worktrees share the main checkout's VM; root-only host handle (`/var/lib/aibox/host`, private); `apply_worktree_mounts` mirror-mounts `project_mirrors` at their host paths under flock and cleans up removed ones; protection scans every root at depth 6 and verifies by mount flags (fixes always-failing `setup`/`start` on OrbStack); `bin/aibox` finds `aibox.yaml` in parent folders and `exec` starts in the caller's folder; Lima refuses worktrees. New `tests/test_worktree.bats`.
- New page: [worktrees](worktrees.md).
- Updated: [host-protection](host-protection.md), [filesystem-isolation](filesystem-isolation.md), [security-model](security-model.md), [commands](commands.md), [runtimes](runtimes.md), [gotchas](gotchas.md), [decisions](decisions.md), [index](index.md).
- Also updated: [overview](overview.md), [configuration](configuration.md) (config found in parent folders), [network-isolation](network-isolation.md) (shared allowlist).
- Reviewed, no change: [architecture](architecture.md), [authentication](authentication.md), [environment-variables](environment-variables.md), [github-access](github-access.md), [mcp-servers](mcp-servers.md), [provisioning](provisioning.md), [open-work](open-work.md).
- VM behavior verified by hand on OrbStack (see [worktrees](worktrees.md) → Testing).

## 2026-12-08: `network.allow_web` (#16)

- Code: `web_allow_rules` in `lib/network.sh` adds TCP 80/443 ACCEPT to any destination (iptables and ip6tables) when `network.allow_web: true`. `aibox status` shows it. Template and README document it. New `tests/test_web.bats`.
- Updated: [network-isolation](network-isolation.md), [configuration](configuration.md), [security-model](security-model.md), [commands](commands.md), [decisions](decisions.md).
- Reviewed, no change: [overview](overview.md).

## 2026-12-06: persistent VM history

- Code: `prepare_history_dir` (start.sh), the history bind with exit-42 restart in `apply_fs_isolation`/`_secure_vm`, setup no longer isolates before provisioning, teardown keeps and prints the history folder, plus a test in `test_protect.bats`.
- Pages: [filesystem-isolation](filesystem-isolation.md), [authentication](authentication.md), [configuration](configuration.md), [security-model](security-model.md), [commands](commands.md), [gotchas](gotchas.md), [decisions](decisions.md), [testing](testing.md), [architecture](architecture.md), [runtimes](runtimes.md), [overview](overview.md), [host-protection](host-protection.md), [provisioning](provisioning.md). README and template updated.
- Reviewed, no change: [environment-variables](environment-variables.md), [github-access](github-access.md), [mcp-servers](mcp-servers.md), [network-isolation](network-isolation.md).

## 2026-12-06: SSH agent forwarding checked

- Found that OrbStack forwards the host SSH agent socket into the VM. `agent` can't open it (`ssh-add -l` gives Permission denied). Recorded in [security-model](security-model.md). No code change.

## 2026-12-04: host-escape hardening and gotcha fixes (fix/security-gotchas)

- Code: VM-local `~/.claude` (one-way config copy, token only in the VM, `claude.share_history` opt-in). New `lib/protect.sh` (read-only `.git`/config files in the VM on every start and exec). Untrusted-input checks in `lib/config.sh`. Env scoped to `orb` in exec. IPv6 default-deny. Path-hashed VM names with exact lookups. Deleted `templates/network-defaults.yaml`. New `tests/test_protect.bats` and VM tests in `test_isolation.bats`.
- New page: [host-protection](host-protection.md).
- Rewritten: [security-model](security-model.md), [filesystem-isolation](filesystem-isolation.md), [authentication](authentication.md), [gotchas](gotchas.md) (it now has a Fixed section).
- Updated: [architecture](architecture.md), [commands](commands.md), [configuration](configuration.md), [environment-variables](environment-variables.md), [github-access](github-access.md), [mcp-servers](mcp-servers.md), [network-isolation](network-isolation.md), [overview](overview.md), [provisioning](provisioning.md), [runtimes](runtimes.md), [testing](testing.md), [decisions](decisions.md), [open-work](open-work.md), [index](index.md).
- VM-side behavior is untested here (no OrbStack). The `.git`/config selection logic was dry-run with stubbed mounts. Host-side checks were exercised with a fake `orb`.

## 2026-12-04: wiki created

- Built the wiki from a full read of `bin/`, `lib/`, `templates/`, `tests/`, `specs/`, the README and git history up to `646b525` (PR #15).
- Ingested PR #15 (Claude Code auto-update on start), which landed during the build: [provisioning](provisioning.md), [configuration](configuration.md), [commands](commands.md), [architecture](architecture.md), [decisions](decisions.md), [open-work](open-work.md).
- Pages: all of them (initial ingest).
- Found during ingest and recorded in [gotchas](gotchas.md): IPv6 not default-denied, `network-defaults.yaml` unused, creds file mode 644, VM name collisions, spec drift.
- Added `CLAUDE.md` (schema + update procedure), `scripts/wiki-check.sh`, the `/wiki` command and a Stop hook.
