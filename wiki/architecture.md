---
title: Architecture and code map
sources: [bin/aibox, lib/common.sh, lib/config.sh, lib/start.sh, lib/setup.sh, lib/exec.sh, lib/protect.sh, install.sh]
updated: 2026-12-08
---

# Architecture and code map

## Entry point

`bin/aibox` sets `set -euo pipefail` and computes `AIBOX_DIR` and `LIB_DIR`. It sources
`lib/common.sh` and then **lazily sources one command file** per subcommand
(`init|setup|start|stop|teardown|status|exec`), calling `cmd_<name> "$@"`. `trust-config` is the
exception: its `cmd_trust_config` lives in `lib/config.sh`.

`install.sh` copies `bin/aibox`, `lib/*.sh` and `templates/*` to `~/.aibox/` and rewrites
`AIBOX_DIR=` in the copy with `sed -i ''`, which is BSD sed, so macOS only. It then symlinks
`/usr/local/bin/aibox`. **The installed copy doesn't track the repo.** Re-run `./install.sh` after
pulling changes, or run `bin/aibox` directly while developing.

## Module graph

```
bin/aibox ── common.sh  (always)
 ├─ init.sh
 ├─ setup.sh ─┬ config.sh
 │            └ start.sh ─┬ config.sh
 │                        ├ network.sh ─ mcp.sh
 │                        ├ github.sh
 │                        └ protect.sh
 ├─ start.sh  (as above)
 ├─ exec.sh  ── config.sh, start.sh (for _secure_vm, github helpers)
 ├─ status.sh ─ config.sh
 ├─ stop.sh  ── config.sh
 └─ teardown.sh ─ config.sh
```

`setup.sh` and `exec.sh` source `start.sh` to reuse `_secure_vm`, `_sync_claude_credentials` and
`_inject_env_vars`. Keep those functions free of `cmd_start` assumptions.

## What lives where

| File | Responsibility |
|------|----------------|
| `lib/common.sh` | Logging/UI helpers (`log_*`, `log_vm_header`, `log_check`, `log_footer`), `get_vm_name`, `detect_runtime`, `vm_exists`/`vm_is_running`/`vm_exec`, `vm_health_check`, **`apply_fs_isolation`**, `check_fs_isolation`, `check_network_rules`, `AIBOX_HOST_MOUNTS`, `resolve_project_path`, the per-VM host state (`vm_state_dir`, `register_config`, `require_registered_config`) and **`apply_boot_lockdown`**. |
| `lib/config.sh` | Hand-rolled awk YAML reader ([configuration](configuration.md)), plus the untrusted-input checks `config_path_safe`, `config_env_file`, `config_post_install` and `env_name_allowed` ([host-protection](host-protection.md)), and `cmd_trust_config`. |
| `lib/setup.sh` | `cmd_setup`, `_setup_orbstack`, `_setup_lima`, `_provision_vm`. See [provisioning](provisioning.md). |
| `lib/start.sh` | `cmd_start`, **`_secure_vm`**, `prepare_history_dir`, `_inject_env_vars`, `_sync_claude_credentials` (with `sync_claude_config`, `_write_agent_file`, `_write_vm_claude_credentials` and `_vm_claude_state`), `_update_claude_code`. |
| `lib/protect.sh` | `apply_project_protection` (read-only `.git`/config files in the VM) and `warn_if_aibox_in_project`. See [host-protection](host-protection.md). |
| `lib/exec.sh` | `cmd_exec`, which runs re-secure checks, re-protects host-run files, builds a scoped env and runs as `agent`, and `_check_claude_auth`. |
| `lib/network.sh` | `DEFAULT_ALLOWED_HOSTS`, `_resolve_host`, `apply_network_rules`. |
| `lib/mcp.sh` | `mcp_allow_enabled`, `mcp_server_hosts` (JXA JSON parsing via `osascript`), and approval of project servers (`mcp_review_project_hosts`, `mcp_allowed_hosts`). |
| `lib/github.sh` | Token resolution and validation. |
| `lib/status.sh`, `stop.sh`, `teardown.sh`, `init.sh` | Simple lifecycle commands. See [commands](commands.md). |

## The central invariant: `_secure_vm`

`_secure_vm` in `lib/start.sh` is the one place that makes a VM safe to use:

1. `warn_if_aibox_in_project`.
2. OrbStack only: pick the history folder (`prepare_history_dir`, or the host's `~/.claude/projects` with `claude.share_history`), then `apply_fs_isolation`. If that exits 42 (the host is already hidden, so history can't be attached), restart the VM once and re-apply. Then `check_fs_isolation`, and **exit 3** if host files are readable or `~/.claude` is the host's.
3. `apply_project_protection`, and **exit 3** if any host-run file is still writable by `agent`.
4. `apply_boot_lockdown`, and **exit 3** if it fails ([filesystem-isolation](filesystem-isolation.md)). Then, with `allow_mcp_servers`, `mcp_review_project_hosts` asks about new `.mcp.json` hosts.
5. `apply_network_rules`, then `check_network_rules`, and **exit 3** if the IPv4 DROP or IPv6 REJECT rules are missing.
6. Report the allowed MCP hosts.

It is called from `setup`, from `start` (even if the VM is already running), and from `exec` when
either check fails. `exec` also runs `apply_project_protection` on every call. The rule is **never run an agent command in an unsecured VM.** OrbStack can
boot a machine on its own, and neither tmpfs overlays nor iptables rules survive a reboot. That is
why `exec` re-checks before every command. See [decisions](decisions.md).

## Common shape of a command

Most `cmd_*` functions follow the same steps:
parse flags, then `require_config`, `detect_runtime`, `resolve_project_path`, `get_vm_name`,
`require_registered_config` (not in `setup`, which registers instead), check VM state, and act. The VM name is `aibox-<basename>-<8 hex cksum of the absolute path>`. Pass the runtime to
`get_vm_name` so a VM created by an older version under the unsuffixed name keeps working. See
[gotchas](gotchas.md).

## Output style

`start` prints a header (`log_vm_header`), one `✓` line per step (`log_check`) and a footer with
the elapsed time and the next command (`log_footer`). Warnings go to stderr. When stdout isn't a
TTY, colors are turned off.
