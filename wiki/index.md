---
title: aibox wiki index
sources: []
updated: 2026-12-08
---

# aibox wiki

This is the LLM-maintained knowledge base for aibox. The rules for maintaining it are in
[`../CLAUDE.md`](../CLAUDE.md). Changes are recorded in [log](log.md).

## Start here

- [overview](overview.md): what aibox is, the typical flow and the threat model in one line
- [architecture](architecture.md): code map, module graph, the `_secure_vm` invariant

## Subsystems

- [security-model](security-model.md): layers of defense, what's shared, known weaknesses
- [host-protection](host-protection.md): stopping the agent from planting code your Mac later runs (git, Claude settings, aibox config)
- [filesystem-isolation](filesystem-isolation.md): Lima mounts vs OrbStack tmpfs hiding, VM-local `~/.claude`, re-applied every start and exec
- [network-isolation](network-isolation.md): iptables allowlist built on the host, default hosts, host services
- [mcp-servers](mcp-servers.md): allowing remote MCP servers from Claude Code config
- [authentication](authentication.md): one-way `~/.claude` copy, Keychain → VM token, auth diagnostics
- [github-access](github-access.md): `GH_TOKEN` vs `use_host_token`, gh credential helper, validation
- [environment-variables](environment-variables.md): pass-through, static and `.aibox-env`; profile.d vs ORBENV
- [provisioning](provisioning.md): what `setup` installs and in what order
- [runtimes](runtimes.md): OrbStack vs Lima capability matrix
- [worktrees](worktrees.md): git worktrees and workspace folders: shared VM, root-only host handle, mirror mounts, config found in parent folders

## Reference

- [commands](commands.md): every subcommand, its flags and its exit codes
- [configuration](configuration.md): `aibox.yaml` keys and the awk parser's rules
- [testing](testing.md): bats, pure-host vs VM tests

## Knowledge

- [decisions](decisions.md): why things are the way they are (from git history)
- [gotchas](gotchas.md): traps, known bugs and security gaps
- [open-work](open-work.md): in-flight branches and candidate improvements
