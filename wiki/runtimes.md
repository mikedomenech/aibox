---
title: VM runtimes (OrbStack vs Lima)
sources: [lib/common.sh, lib/setup.sh, specs/research.md]
updated: 2026-12-08
---

# VM runtimes: OrbStack vs Lima

`detect_runtime` picks `runtime:` from config or `--runtime`. On `auto` it prefers OrbStack if
`orb` exists **and** `orb list` succeeds, meaning the app is running. Otherwise it uses Lima. Docker
was rejected because containers share the kernel. UTM and Tart were rejected as too heavy or too
limited. See `specs/research.md`.

| Capability | OrbStack | Lima |
|-----------|----------|------|
| Startup | ~2s | ~10–15s |
| Host FS visible | **Yes, all of it.** aibox hides it with tmpfs | No. Only the project is mounted |
| VM-local `~/.claude` copy + OAuth token | Yes | Yes **(untested)** |
| History survives teardown (`~/.aibox-data/history/<vm>`) | Yes | No (VM disk only) |
| `claude.share_history` | Yes | No |
| `.claude.json` copy | Yes | Yes |
| Host-run file protection | Yes | Yes |
| Git worktrees ([worktrees](worktrees.md)) | Yes (mirror mounts) | No: refused from a linked worktree |
| `github.use_host_token` | Yes | No (warns) |
| Env via `ORBENV` on exec | Yes | No **(gap)** |
| `host.internal` for host services | Yes | Gateway fallback only |
| CPU/memory/disk limits | **Ignored.** OrbStack manages resources engine-wide | Applied from config |
| Run as agent | `orb run -m <vm> -u agent -w <vm_workdir>` | `limactl shell --workdir /workspace <vm> -- sudo -u agent` |

In practice OrbStack is the primary, well-exercised path, and Lima is less tested **(unverified;
recent PRs only exercised OrbStack)**. Whenever you change a runtime-specific `case`, check the
other arm.

## Hardening added 2026-12-08, by runtime

Config registration, MCP approval, profile.d quoting, the network policy and `_write_agent_file`
apply to both runtimes. The boot lockdown and pinning are installed on both, but have only been
run on OrbStack **(Lima unverified)**. Hiding the host mounts stays OrbStack-only, because Lima
never mounts them.
