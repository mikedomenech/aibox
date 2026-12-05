---
title: Network isolation
sources: [lib/network.sh, lib/mcp.sh, templates/network-defaults.yaml, tests/test_network.bats, tests/test_mcp.bats]
updated: 2026-12-04
---

# Network isolation

## How rules are built (`apply_network_rules`)

Everything is computed **on the host** and sent to the VM as one `bash -c "rule; rule; …"` string.

1. `iptables -F OUTPUT`, then ACCEPT for loopback, `ESTABLISHED,RELATED`, and DNS (udp and tcp 53, any destination).
2. If `network.allow_defaults` (default `true`) is set: resolve each `DEFAULT_ALLOWED_HOSTS` entry with `_resolve_host`, then add `-d <ip> --dport <port> -j ACCEPT`.
3. Custom `network.allow[]` entries from `aibox.yaml`, plus the remote MCP server hosts if `network.allow_mcp_servers` is set. See [mcp-servers](mcp-servers.md).
4. `network.host_services[]` ports: allow to the VM's `host.internal` IPv4, its IPv6 (via `ip6tables`) and its default gateway.
5. Default deny: `-p tcp -j DROP` and `-p udp -j DROP`.

`check_network_rules` only checks that `-p tcp -j DROP` is present in `iptables -S OUTPUT`.

## Authoritative default list

**`DEFAULT_ALLOWED_HOSTS` in `lib/network.sh` is the real list.** `templates/network-defaults.yaml`
is **not read by any code**, and it is missing `github.com:22`, `cli.github.com`,
`raw.githubusercontent.com` and `objects.githubusercontent.com`. When you change defaults, update
the array, the README table and this page. Either delete the YAML or keep it in sync.

Current defaults: npm registry, PyPI (+ files), github.com (443 + 22), api.github.com,
cli.github.com, raw/objects.githubusercontent.com, api.anthropic.com, deb.nodesource.com, go.dev,
sh.rustup.rs and static.rust-lang.org.

## DNS resolution happens on the host, at start

`_resolve_host` uses `host` if it exists, otherwise `getent`, and keeps only A records (IPv4).
This was chosen because the VM lacked `dig`, and resolving inside a generated script caused quoting
bugs (commit `ca9ec04`). The consequences:

- Rules are a **snapshot of IPs at `start`/`setup` time**. If a CDN rotates IPs, connections fail until the next `aibox start`. The README says "cached at setup time", but they are actually refreshed on every `start` and on any re-secure.
- If the host can't resolve a name, its rule is silently skipped.

## Host services

`host.internal` is OrbStack-specific. On Lima only the gateway fallback applies **(unverified that
it reaches host services on Lima)**. The `aibox.yaml` value is a port, and the destination is
always the host.

## Gaps

These are listed in [security-model](security-model.md) and [gotchas](gotchas.md): IPv6 isn't
default-denied, DNS is open, and matching is by IP, not hostname.

## Adding a default host

1. Add `"host:port"` to `DEFAULT_ALLOWED_HOSTS`.
2. Update the README "Network Defaults" table.
3. Update this page, and the log.
