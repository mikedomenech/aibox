---
title: Security model
sources: [lib/common.sh, lib/setup.sh, lib/start.sh, lib/exec.sh, lib/network.sh, README.md]
updated: 2026-12-04
---

# Security model

## What aibox defends against

An agent that is careless, confused or over-eager. It might read `~/.ssh`, touch other projects,
hit a local database or send data to an arbitrary host. aibox is **not** a hardened sandbox
against an adversary who already has code execution with root in the VM.

## Layers

| Layer | Mechanism | Where |
|-------|-----------|-------|
| Filesystem | Only the project is bind-mounted to `/workspace`. On OrbStack, host mounts are hidden under mode-000 tmpfs. | [filesystem-isolation](filesystem-isolation.md) |
| Privilege | `agent` user, no sudo. All `exec` commands run as `agent`. | `_setup_orbstack`, `cmd_exec` |
| Network | iptables OUTPUT default-deny with an IP allowlist resolved on the host. | [network-isolation](network-isolation.md) |
| Env | Only listed vars and `.aibox-env` reach the VM. The host env is not inherited. | [environment-variables](environment-variables.md) |
| Self-healing | `exec` verifies fs and network protections before every command and re-applies them if they're missing. | `_secure_vm` |

## Deliberately shared with the VM

- The project directory (read-write).
- `~/.claude` (bind-mounted, OrbStack) for conversation history, plugins and OAuth credentials. **The agent can read your Claude OAuth token.**
- A copy of `~/.claude.json` with `installMethod` patched to `npm`.
- A GitHub token, if configured. Scope it. See [github-access](github-access.md).
- DNS to any resolver.

## Known weaknesses

These are covered in detail in [gotchas](gotchas.md).

- **OrbStack root can undo it all.** The host is still mounted under the tmpfs overlays. Root in the VM can `umount` them. The barrier is that `agent` has no sudo. Lima is stronger because the host is never mounted.
- **IPv6 is not filtered.** Only IPv4 `iptables` gets a default-deny. `ip6tables` gets nothing except host-service accept rules. **(unverified whether the VM has a routable IPv6 path)**
- **DNS is open** (udp/tcp 53 to any destination), so DNS tunneling is possible.
- **Allowlists are by IP.** Shared CDN IPs, such as GitHub's or Fastly's, allow any host on the same IP.
- **The OAuth token is written to the host** at `~/.claude/.credentials.json` with mode `644`.
