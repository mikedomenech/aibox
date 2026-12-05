---
title: Open work
sources: [specs/spec.md, specs/tasks.md]
updated: 2026-12-04
---

# Open work

## Unmerged branches (as of 2026-12-04)

| Branch | What | Touches |
|--------|------|---------|
| `add-railway-cli` | Railway CLI as a provisionable tool (2026-04-01, stale) | `lib/setup.sh`, template |

Other remote branches (`feat/auto-update-claude` (#15), `add-gh-cli`, `harden-fs-isolation`, `oauth-credential-sync`, …) are
already merged.

When one of these lands, move it to [decisions](decisions.md) if it made a choice, update the
affected pages, and remove it here.

## Candidate improvements (from the wiki build, not yet tracked)

See [gotchas](gotchas.md) for details.

- Run the new VM tests (`test_isolation.bats`) on OrbStack and on Lima. Lima OAuth and protection are untested.
- Restrict `allow_mcp_servers` to hosts the host itself configured (ignore an agent-created `.mcp.json`), or require confirmation for new hosts.
- Protect files created mid-session (inotify watcher, or re-protect from a Claude Code hook in the VM).
- Quote `.aibox-env` values when writing profile.d.
- Lima parity: env delivery on exec, host services.
- `status` should show live iptables, MCP hosts and protection state.
- A command to refresh or upgrade tools other than Claude Code without teardown.
- Spec edge cases still open in `specs/spec.md`: a Docker-in-VM story, and large `node_modules` sharing.
