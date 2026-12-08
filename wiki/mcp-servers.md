---
title: MCP servers
sources: [lib/mcp.sh, lib/network.sh, lib/start.sh, tests/test_mcp.bats]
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

## `mcp_server_hosts <project_path>`

This reads `~/.claude.json` (override it with `AIBOX_CLAUDE_JSON`, which tests use). It takes the
top-level `mcpServers`, `projects[<project_path>].mcpServers`, and `<project>/.mcp.json`
`mcpServers`. It extracts `host:port` from each `url`, with the port defaulting to 443 for https
and 80 for http, and prints unique lines.

JSON is parsed with **JavaScript for Automation via `osascript`**, so it has no jq dependency. It is
**macOS-only**: without `osascript` the function returns nothing and no MCP hosts are allowed.

The output goes into `apply_network_rules` as custom rules. `_secure_vm` prints them as
`✓ MCP servers allowed — host, host`.

OAuth logins for remote MCP servers are part of the Keychain credentials JSON, which is copied into
the VM along with the Claude login. See [authentication](authentication.md).

**`.mcp.json` is project content.** Inside the VM an existing one is read-only. If none exists,
the agent could create one, and the next `start` would allowlist its hosts. See
[host-protection](host-protection.md).
