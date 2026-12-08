---
title: Overview
sources: [README.md, bin/aibox, specs/spec.md]
updated: 2026-12-08
---

# aibox overview

aibox lets you give an AI coding agent like Claude Code broad autonomy without giving it your
Mac. It creates one Linux VM per project. The VM has:

- **Only the project directory** mounted, at `/workspace`. The rest of the host filesystem is hidden. See [filesystem-isolation](filesystem-isolation.md).
- **Default-deny outbound network** with a host allowlist enforced by iptables in the VM. See [network-isolation](network-isolation.md).
- **An unprivileged `agent` user** with no sudo. Every `aibox exec` command runs as this user, and nothing of its runs at VM boot.
- **One config per VM**: aibox only uses the `aibox.yaml` a VM was set up with (or an identical copy), so a config the agent writes is ignored. `aibox trust-config` changes it.
- **Read-only host-run files**: `.git/config`/hooks, project Claude settings and aibox's own config can't be changed from the VM, so the agent can't plant code that your Mac runs later. See [host-protection](host-protection.md).
- **Credentials passed in deliberately**: Claude OAuth copied from the macOS Keychain into the VM only (with a one-way copy of your Claude config; VM history and memory are kept in `~/.aibox-data/history/<vm>`), an optional GitHub token, and only the env vars you list. See [authentication](authentication.md), [github-access](github-access.md) and [environment-variables](environment-variables.md).

It is a set of plain Bash scripts with no dependencies beyond a VM runtime: OrbStack (preferred) or
Lima. See [runtimes](runtimes.md).

## Typical flow

```
aibox init      # writes aibox.yaml + .aibox-env.example, gitignores .aibox-env
aibox setup     # create VM, provision tools, secure it
aibox start     # (re)secure VM, sync creds, inject env, check GitHub token
aibox exec claude
```

Every command except `init` reads the nearest `aibox.yaml`, in the current directory or a parent,
and `exec` starts in the matching subfolder inside the VM. One `aibox.yaml` can therefore cover a
single repo or a folder of repos, and git worktrees work on OrbStack. See
[configuration](configuration.md), [commands](commands.md) and [worktrees](worktrees.md).

## Threat model in one line

The design protects the host from an agent that makes **mistakes or overreaches**. It does not
protect against a determined adversary inside the VM, especially on OrbStack. See
[security-model](security-model.md).

## Status

Version `0.1.0` (`bin/aibox`). It started inside the noonstack monorepo (speckit feature
`003-vm-isolation`) and was extracted to its own repo on 2026-03-08. In-flight work is listed in
[open-work](open-work.md).
