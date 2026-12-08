---
title: MCP servers
sources: [lib/mcp.sh, lib/network.sh, lib/start.sh, lib/setup.sh, tests/test_mcp.bats]
updated: 2026-12-08
---

# MCP servers inside the VM

Added in PR #14 (`network.allow_mcp_servers`, on by default in the template, **off** if the key
is absent: `mcp_allow_enabled` defaults to `false`).

## Kinds of MCP servers and what each needs

| Kind | Network needed | Handled by |
|------|---------------|-----------|
| claude.ai connectors (Notion, etc.) | Proxied via `api.anthropic.com` | Already in the defaults |
| Remote HTTP/SSE servers in Claude Code config | Their own host | `mcp_server_hosts` → allowlist |
| Local stdio servers | None from aibox. They run in the VM, but any hosts they call must be allowed separately. | N/A |

## `mcp_server_hosts <project_path> [user|project|all]`

This reads `~/.claude.json` (override it with `AIBOX_CLAUDE_JSON`, which tests use). It takes the
top-level `mcpServers`, `projects[<project_path>].mcpServers`, and `<project>/.mcp.json`
`mcpServers`. It extracts `host:port` from each `url`, with the port defaulting to 443 for https
and 80 for http, and prints unique lines. The second argument picks the source: `user` is
`~/.claude.json` only, `project` is `.mcp.json` only. Host names must be letters, digits, dots and
hyphens; anything else is dropped (they are printed with `echo -e` and put into iptables commands,
and a name with escape codes could hide its own line in the terminal).

JSON is parsed with **JavaScript for Automation via `osascript`**, so it has no jq dependency. It is
**macOS-only**: without `osascript` the function returns nothing and no MCP hosts are allowed.

## Approval of project servers

`~/.claude.json` is on the Mac only, so its servers are trusted. `.mcp.json` is in the project, and
the agent can create or (through gaps) change it. So its hosts join the allowlist only after you
approve them, once per VM:

- `mcp_review_project_hosts` runs in `_secure_vm` before the network rules. For each `.mcp.json`
  host not in `~/.aibox-data/vms/<vm>/mcp-approved` it asks `[y/N]` on the terminal. Without a
  terminal (scripts, or `exec` re-securing a VM) it warns and leaves the host blocked.
- `setup` approves the hosts present at that moment without asking (`AIBOX_MCP_SEED=1`): no agent
  has run in the new VM yet. It clears older approvals for that VM name first.
- `mcp_allowed_hosts` is what `apply_network_rules` uses: user hosts, plus project hosts that are
  both in `.mcp.json` now and approved. `_secure_vm` prints them as `✓ MCP servers allowed — host, host`.
- `teardown` deletes the approvals with the rest of `~/.aibox-data/vms/<vm>`.

OAuth logins for remote MCP servers are part of the Keychain credentials JSON, which is copied into
the VM along with the Claude login. See [authentication](authentication.md).

**`.mcp.json` is project content.** Inside the VM an existing one is read-only. If none exists,
the agent can create one, which is why its hosts need approval. See
[host-protection](host-protection.md).
