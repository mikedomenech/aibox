---
title: Network isolation
sources: [lib/network.sh, lib/mcp.sh, lib/common.sh, tests/test_network.bats, tests/test_mcp.bats, tests/test_protect.bats, tests/test_web.bats]
updated: 2026-12-08
---

# Network isolation

## How rules are built (`apply_network_rules`)

Everything is computed **on the host** and sent to the VM as one `bash -c "rule; rule; …"` string.

0. One `vm_exec` reads the VM's resolvers (`nameserver` lines of `/etc/resolv.conf` and `/run/systemd/resolve/resolv.conf`).
1. `iptables -P OUTPUT DROP`, **then** `iptables -F OUTPUT`, then ACCEPT for loopback, `ESTABLISHED,RELATED`, and DNS (udp and tcp 53) **to those resolvers only**. If no resolver could be read, DNS is allowed to any destination, as before. The policy is set before the flush so the network is never open while rules are rebuilt (sessions may be running during `start`), and it also denies protocols other than TCP and UDP, such as ICMP. Outbound `ping` no longer works.
2. If `network.allow_web` is `true` (default `false`): `-p tcp --dport 80` and `--dport 443 -j ACCEPT` to **any** destination, for both iptables and ip6tables (`web_allow_rules`). Other ports still hit the default deny.
3. If `network.allow_defaults` (default `true`) is set: resolve each `DEFAULT_ALLOWED_HOSTS` entry with `_resolve_host`, then add `-d <ip> --dport <port> -j ACCEPT`.
4. Custom `network.allow[]` entries from `aibox.yaml`, plus the allowed remote MCP server hosts (`mcp_allowed_hosts`) if `network.allow_mcp_servers` is set. See [mcp-servers](mcp-servers.md). An entry whose host isn't a plain name or whose port isn't a number is skipped with a warning: these strings become commands that run as root in the VM.
5. `network.host_services[]` ports: allow to the VM's `host.internal` IPv4, its IPv6 (via `ip6tables`) and its default gateway. `host.internal` is looked up **inside the rule script** (`H4=$(getent ahostsv4 host.internal …)`), after the DNS rules, not by a separate `vm_exec` beforehand: right after a boot the lockdown blocks DNS, and the earlier lookup came back empty (and, through `grep` under `pipefail`, made `exec` exit 1 without a message). The gateway comes from `ip route`, which needs no DNS.
6. Explicit `-p tcp -j DROP` and `-p udp -j DROP` at the end. The policy already drops everything; these stay because `check_network_rules` looks for them.
7. **IPv6** (`rules6`), only if the VM has an IPv6 stack (`/proc/net/if_inet6`): policy DROP, flush, then accept loopback, established traffic, **ICMPv6** (neighbor discovery needs it), DNS, the `allow_web` ports (if set) and the host-service `host.internal` IPv6, then `-p tcp -j REJECT` and `-p udp -j REJECT`. The rules are chained with `&&`, so a failure leaves the REJECT rules out and the check fails. Allowlisted hosts are IPv4-only (A records), so IPv6 is otherwise closed. REJECT rather than DROP makes clients that try IPv6 first fall back to IPv4 immediately instead of hanging.

`check_network_rules` checks that `-p tcp -j DROP` is in `iptables -S OUTPUT`, and, when the VM
has IPv6, that `-p tcp -j REJECT` is in `ip6tables -S OUTPUT`.

## At boot

`aibox-lockdown.service` (installed by `apply_boot_lockdown` in `lib/common.sh`) sets policy DROP
with only loopback and established traffic allowed, before the network comes up. The VM stays
closed until the next `start` or `exec` puts the allowlist back. See
[filesystem-isolation](filesystem-isolation.md).

## Authoritative default list

**`DEFAULT_ALLOWED_HOSTS` in `lib/network.sh` is the only list.** (A `templates/network-defaults.yaml`
existed, was never read, and drifted. It was deleted on 2026-12-04.) When you change defaults,
update the array, the README table and this page.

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

These are listed in [security-model](security-model.md) and [gotchas](gotchas.md): DNS tunneling
through the resolver, and matching by IP, not hostname.

Rules are per VM. Since worktrees share their repo's VM, and a folder-level `aibox.yaml` gives
several repos one VM, they all share one allowlist: the union of what those repos need.

## Adding a default host

1. Add `"host:port"` to `DEFAULT_ALLOWED_HOSTS`.
2. Update the README "Network Defaults" table.
3. Update this page, and the log.
