---
title: Security model
sources: [lib/common.sh, lib/setup.sh, lib/start.sh, lib/exec.sh, lib/network.sh, lib/protect.sh, README.md]
updated: 2026-12-08
---

# Security model

## What aibox defends against

An agent that is careless, confused or over-eager. It might read `~/.ssh`, touch other projects,
hit a local database, send data to an arbitrary host, or **leave behind code that your Mac
later runs**. aibox is **not** a hardened sandbox against an adversary who already has root
in the VM.

## Layers

| Layer | Mechanism | Where |
|-------|-----------|-------|
| Filesystem | Only the project is bind-mounted to `/workspace`. On OrbStack, host mounts are hidden under mode-000 tmpfs | [filesystem-isolation](filesystem-isolation.md) |
| Privilege | `agent` user, no sudo. All `exec` commands run as `agent` | `_setup_orbstack`, `cmd_exec` |
| Network | iptables (IPv4) and ip6tables (IPv6) default-deny, with an IPv4 allowlist resolved on the host. `allow_web` opens 80/443 to any host | [network-isolation](network-isolation.md) |
| Host-run files | `.git/config`/hooks, project Claude settings and `aibox.yaml` are read-only in the VM, `.aibox-env` is hidden, and aibox treats project files as untrusted | [host-protection](host-protection.md) |
| Claude config | The VM gets a one-way copy of `~/.claude`. Its OAuth token lives only on the VM's disk | [authentication](authentication.md) |
| Env | Only listed vars and `.aibox-env` (validated) reach the VM. Values are scoped to the `orb` command | [environment-variables](environment-variables.md) |
| Self-healing | `exec` verifies fs and network protections before every command, re-applies them if missing, and re-protects host-run files every time | `_secure_vm`, `cmd_exec` |

## Deliberately shared with the VM

- The project directory (read-write, minus the protected files).
- A **copy** of `~/.claude` config and `~/.claude.json` (mode 600 in the VM). **The agent can read your Claude OAuth token** (it needs it) and any secrets in those config files, such as MCP headers.
- `~/.aibox-data/history/<vm>` (read-write, OrbStack), the VM's conversation history and memory. The host never reads it.
- With `claude.share_history: true`, the host's `~/.claude/projects` instead. The agent can then edit transcripts and auto-memory that Claude sessions on your Mac read, which is a prompt-injection path. It's off by default.
- A GitHub token, if configured. Scope it. See [github-access](github-access.md).
- DNS to any resolver.

## Known weaknesses

These are covered in detail in [gotchas](gotchas.md) and [host-protection](host-protection.md).

- **OrbStack root can undo it all.** The host is still mounted under the tmpfs overlays and at the root-only handle `/var/lib/aibox/host` (used for [worktrees](worktrees.md)), and the read-only binds are VM mounts. The barrier is that `agent` has no sudo. Lima is stronger because the host is never mounted.
- **OrbStack forwards the host SSH agent** into every machine (`SSH_AUTH_SOCK=/opt/orbstack-guest/run/host-ssh-agent.sock`, mode 660, owned by the default user and the `orbstack` group). `agent` gets `Permission denied` (checked 2026-12-06), so it can't use your SSH keys. Never add `agent` to the `orbstack` group or the default user's group.
- **DNS is open** (udp/tcp 53 to any destination), so DNS tunneling is possible.
- **Allowlists are by IP.** Shared CDN IPs, such as GitHub's or Fastly's, allow any host on the same IP.
- **`allow_web: true` opens exfiltration.** The agent can then POST project files or tokens to any website. It's off by default.
- **Project code is agent code.** Anything you run on the host from the project is code the agent wrote.
