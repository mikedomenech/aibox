---
title: Open work
sources: [specs/spec.md, specs/tasks.md]
updated: 2026-12-08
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
- Protect files created mid-session (inotify watcher, or re-protect from a Claude Code hook in the VM).
- Hide the host mounts at VM boot too, not only on the next aibox command (needs to know when OrbStack mounts the host during boot). Today the boot lockdown keeps the agent from running instead.
- Run the 2026-12-08 hardening on Lima: boot lockdown, pinning and `_write_agent_file` are untested there.
- Make allowlisted hosts with rotating single A records (`github.com`) reliable: resolve several times, or allow the published ranges.
- Pin DNS harder (a filtering resolver) to close tunneling through the VM's resolver.
- Lima parity: env delivery on exec, host services.
- `status` should show live iptables, MCP hosts and protection state.
- A command to refresh or upgrade tools other than Claude Code without teardown.
- Spec edge cases still open in `specs/spec.md`: a Docker-in-VM story, and large `node_modules` sharing.
