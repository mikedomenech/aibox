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

- Default-deny IPv6 (`ip6tables -A OUTPUT -j DROP`, or disable IPv6).
- Delete or wire up `templates/network-defaults.yaml`.
- Write credentials with mode `600` if the VM can still read them.
- Quote `.aibox-env` values when writing profile.d.
- Lima parity: env delivery on exec, host services.
- Include the project path hash in the VM name to avoid collisions.
- `status` should show live iptables, MCP hosts and protection state.
- A command to refresh or upgrade tools other than Claude Code without teardown.
- Spec edge cases still open in `specs/spec.md`: a Docker-in-VM story, and large `node_modules` sharing.
