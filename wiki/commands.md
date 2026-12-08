---
title: Commands
sources: [bin/aibox, lib/init.sh, lib/setup.sh, lib/start.sh, lib/stop.sh, lib/teardown.sh, lib/status.sh, lib/exec.sh, specs/contracts/cli-commands.md]
updated: 2026-12-08
---

# Commands

Every command except `init` needs `aibox.yaml`. Without `--config`, aibox uses the nearest `aibox.yaml` in the current folder or a parent and runs from there (`_enter_config_dir`; see [worktrees](worktrees.md)). They resolve the
runtime, `project_path` and the VM name the same way. See [architecture](architecture.md).

| Command | Flags | What it does | Exit codes |
|---------|-------|--------------|------------|
| `init` | `--force`, `--preset <node\|python\|go\|rust\|fullstack>` | Writes `aibox.yaml` and `.aibox-env.example`, and gitignores `.aibox-env` | 1 if config exists or the preset is unknown |
| `setup` | `--config`, `--runtime` | `validate_config` → create VM → [provision](provisioning.md) → `_secure_vm` → sync creds → inject env → check GitHub token | 1 config error or VM exists · 2 no runtime · 3 create/provision/secure failed |
| `start` | `--config` | Starts the VM if it's stopped (with a health check: 3 retries, 2s apart). **Always** runs `_secure_vm` (including host-run file protection), the Claude config and login copy, Claude Code auto-update, env injection and the GitHub token check | 1 VM missing · 3 start or secure failed |
| `exec` | `--config` (**must be first**), then the command | Requires a running VM. Re-secures it if a check fails, **re-protects host-run files every time**, runs the Claude auth preflight, mirror-mounts the project or worktree (OrbStack), and runs the command as `agent` in `vm_workdir` (`/workspace`, plus the caller's subfolder; a linked worktree's own path) with env scoped to `orb` | the command's own code · 1 not running · 3 VM died mid-command or protection failed |
| `status` | `--json`, `--config` | Status (running, stopped or unresponsive), resources, network rules from config, env var **names** | 1 VM missing |
| `stop` | `--force`, `--config` | `orb stop` / `limactl stop` | 1 not running |
| `teardown` | `--yes/-y`, `--config` | Confirms, force-stops, deletes the VM. Host files are untouched, and so is the history folder (`~/.aibox-data/history/<vm>`, path printed) | 1 missing/failed · 2 cancelled |

## Notes

- Running `start` on an already-running VM is normal and useful. It re-secures the VM and re-syncs credentials. The one exception: the first `start` after upgrading from a version that shared `~/.claude` **restarts the VM once** to attach the history folder, which ends sessions running in it.
- `status` shows the network *config*, not live iptables, and doesn't list defaults or MCP hosts individually. It shows a `Web:` line when `allow_web` is on. `--json` includes name, status, runtime, project and resources only.
- `stop` exits 1 when the VM is already stopped, so scripts should use `|| true`.
- `specs/contracts/cli-commands.md` describes an earlier design. Its exit codes for start "2 already running" and stop timeouts don't match the code. This page is the current reference.

## Adding a command

Add a `case` arm in `bin/aibox` `main()`, add it to `usage()`, create `lib/<name>.sh` with
`cmd_<name>`, update the README commands table and this page, and add the new file to this page's
`sources`.
