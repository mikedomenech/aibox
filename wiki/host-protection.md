---
title: Protecting the host from agent-written code
sources: [lib/protect.sh, lib/config.sh, lib/common.sh, lib/exec.sh, lib/start.sh, bin/aibox, tests/test_protect.bats, tests/test_isolation.bats]
updated: 2026-12-08
---

# Protecting the host from agent-written code

## The threat

The VM keeps the agent from *reading or running* things on the host directly. But the
project directory is shared read-write, and some files in it are **run or read by the
host**. If the agent can edit those, it gets code running on your Mac later, with no VM
escape needed. This was found on 2026-12-04, when a session running inside aibox could edit
aibox's own source, `.git/config`, `.aibox-env` and the host's `~/.claude/settings.json`.

| Vector | How it reaches the host | Defense |
|--------|-------------------------|---------|
| Host `~/.claude` (settings hooks, plugins, commands, history and memory) | Claude Code on the host runs hooks as you and reads memory | The VM gets a **one-way copy** of config. Its history goes to `~/.aibox-data/history/<vm>`, which the host never reads. See [authentication](authentication.md) and [filesystem-isolation](filesystem-isolation.md) |
| `.git/config` (`core.fsmonitor`, `core.hooksPath`, aliases), `.git/hooks` | git on the host | Read-only in the VM |
| `core.hooksPath` dir in the worktree (husky) | git on the host | Read-only in the VM |
| `.claude/settings*.json`, `.mcp.json` in projects | Claude Code on the host runs hooks and stdio MCP commands | Read-only in the VM (`protect.claude_settings`) |
| Scripts that hook commands in `.claude/settings*.json` run | Same: a read-only settings file that runs `scripts/x.sh` is only as safe as `x.sh` | Read-only in the VM, when they are files in the project (best effort) |
| Renaming a folder above a protected file (`mv .claude .claude.old`, then a new `.claude/settings.json`) | The Mac reads the new file at the old path | Every folder between the root and a protected path is pinned (a mount point, so it can't be renamed or removed) |
| `aibox.yaml` | aibox on the host: `env_file`/`post_install` could point at `~/.ssh/id_rsa` and copy it into the VM, and `project_path` could mount more | Read-only in the VM, plus host-side path checks |
| A new `aibox.yaml` in a subfolder | aibox walks up from the current folder and would use it (`project_path: ..` keeps the VM name): `github.use_host_token`, `env.pass_through` of any host variable, `allow_web` | One registered config per VM (`require_registered_config`) |
| `provision.post_install` script | `aibox setup` runs it as a sudo-capable user in the next VM, before the host is hidden | Read-only in the VM |
| Files in the agent's home that root writes (`~/.claude.json`, `~/.claude/.credentials.json`, the `~/.claude` tree) | A symlink planted there made root write to, then `chown agent`, any file in the VM (`/etc/passwd`), which is root in the VM | Written and unpacked as `agent`, never by root. See [authentication](authentication.md) |
| Jobs that run at VM boot (cron `@reboot`, lingering systemd user units) | They would run before aibox re-applies the hiding and the network rules | Boot lockdown. See [filesystem-isolation](filesystem-isolation.md) |
| `.aibox-env` | aibox on the host. A planted `PATH=` once ran a fake `orb`. It also holds secrets | Hidden in the VM, plus host-side name checks, plus scoped env |
| aibox's own source | Runs on the host | Warning only. Use the installed copy |

## VM side: `apply_project_protection` (`lib/protect.sh`)

A root script (`_PROTECT_SCRIPT`) runs in the VM on every `start` (through `_secure_vm`) and on
**every `exec`**, so repos created since the last command are covered.

- It scans each **root**: `/workspace` plus the mirrored paths from `project_mirrors` (a read-only bind covers one mount point, so a file reachable through `/workspace` and a mirror is protected at both; see [worktrees](worktrees.md)). It finds `.git` dirs under each root (maxdepth 6, so worktrees kept in `.worktrees/<repo>/<branch>` are reached; pruning `node_modules`, `.venv`, `venv`, `target` and `dist`). For each one it protects `hooks/`, every `config` and `config.worktree` (including submodules under `modules/` and `worktrees/`), and a `core.hooksPath` dir.
- It finds `aibox.yaml` (read-only), `.aibox-env` (hidden), `.claude/settings.json`, `.claude/settings.local.json` and `.mcp.json` (read-only), plus a custom `env_file` (hidden) and the `post_install` script (read-only), which are passed as extra args after `--` separators (`_vm_path_of` maps their host paths into the VM).
- **Hook scripts** (`hook_targets`): for each settings file it greps the `"command"` strings, splits them into words, strips `$CLAUDE_PROJECT_DIR/` and `./`, and makes read-only every word that is a regular file under the folder above `.claude`. It is a heuristic: it misses scripts reached through an interpreter flag, a wrapper or an absolute path.
- Read-only means `mount --bind p p && mount -o remount,bind,ro p`. Hidden means binding an empty root-owned mode-000 file (`/var/lib/aibox/empty`) over the file. Already-mounted paths are skipped. A bound file can't be deleted or renamed (EBUSY). Symlinks are refused (the mount would land on the target), which fails the run.
- **Pinning** (`pin_parents`): a bound file can't be renamed, but until 2026-12-08 its parent folder could, which put agent-written content at the path the Mac reads (confirmed in a scratch dir). Now each folder from the protected path up to the root (exclusive) is bound onto itself with `mount --rbind d d`, then made private (`mount --make-rprivate d`). A mount point can't be renamed or removed. The pin must be private: OrbStack's mounts are shared, and a read-only bind made under a shared self-bind is propagated back onto itself, leaving a second, writable copy on top (seen on OrbStack 2026-12-08 as "still writable" for every path). `--rbind` (not `--bind`) keeps mounts already made below the folder visible when a folder is pinned on a later run. The price: `rename(2)` and hard links across a pinned folder's boundary fail with `EXDEV` (`mv` falls back to copy and delete), and the agent can't rename or delete repo folders, `.git` or `.claude`.
- It **verifies** each read-only path by its mount flags (`findmnt --mountpoint`, must include `ro`), and hidden files as `agent` with `test -r`. It also checks that every pinned folder is a mount point. It exits 1 if anything is still writable, readable or unpinned. (`test -w` was used until 2026-12-08, but on OrbStack's virtiofs it reports read-only binds as writable, so `setup`/`start` always failed.) `_secure_vm` exits 3. `exec` refuses to run the command.
- It prints `repos=N paths=M`. `start` shows "✓ Host-run files protected — N git repo(s)".

Config: `protect.git` (default `true`) and `protect.claude_settings` (default `true`).
`aibox.yaml` and `.aibox-env` are always protected.

## Host side: aibox treats project files as untrusted (`lib/config.sh`)

- `config_path_safe` refuses a path that is a **symlink** or resolves (with `cd -P`) **outside the config file's directory**. It is used by `config_env_file`, which every reader of `env_file` goes through (exec, start, github, the auth check), and by `post_install` in setup.
- `env_name_allowed` rejects invalid names, plus `PATH HOME USER LOGNAME SHELL IFS ENV BASH_ENV SHELLOPTS BASHOPTS PS4 PROMPT_COMMAND CDPATH GLOBIGNORE TMPDIR ORBENV`, and `LD_*`, `DYLD_*`, `BASH_FUNC_*` and `ORB_*`. It's used in exec and in `_inject_env_vars`.
- `cmd_exec` no longer `export`s `.aibox-env` values into its own process. It runs `env K=V … ORBENV=… "$(command -v orb)" run …`, with `orb` resolved before any project values apply.
- `warn_if_aibox_in_project` warns on start when `AIBOX_DIR` is inside the project.
- **One config per VM** (`lib/common.sh` → `register_config`, `require_registered_config`). `setup` writes the config file's physical path to `~/.aibox-data/vms/<vm>/config`, which the VM can't reach (only `~/.aibox-data/history/<vm>` is mounted). `start`, `exec`, `stop`, `status` and `teardown` exit 1 when the config they found is neither a registered file nor **byte-identical to one**. The identical-copy rule is for git worktrees, which carry their own checkout of the repo's `aibox.yaml`: a copy that says the same thing grants nothing new. A worktree whose `aibox.yaml` differs (a branch that changes it) needs `aibox trust-config`, which appends to the list. A VM from before this existed gets its config recorded by its next `start` (not by `exec`). `aibox trust-config` (`cmd_trust_config` in `lib/config.sh`) re-registers after you move the file; it shows the path and asks first. `teardown` deletes the record.
- `validate_config` accepts only digits for `resources.*`. `[[ x -lt y ]]` evaluates its operands as arithmetic, so `cpu: a[$(cmd)]` used to run `cmd` on the Mac.
- `network.allow[]` hosts and ports, `host_services` ports and MCP host names are checked against a plain pattern before they go into the iptables commands that run as root in the VM (`apply_network_rules`, `mcp_server_hosts`).
- Values written to `/etc/profile.d/aibox-env.sh` are single-quoted (`_sh_quote`). See [environment-variables](environment-variables.md).

## Known limits

- **New files aren't covered until the next `exec` or `start`.** A long-running `aibox exec claude` session can `git init` a repo or create a `.claude/settings.json` and use it within that session. The host would run it if you use it before the next aibox command. The same goes for a brand-new `aibox.yaml` in a subfolder, but that one is refused by the registered-config check.
- **The first `start` of an older VM trusts the config it finds** (there is no record yet). Run it from the folder that holds your real `aibox.yaml`.
- **Project content is still code the agent wrote**: npm scripts, Makefiles, `.envrc` (direnv re-prompts after changes), `.vscode` tasks, `.husky` scripts when `core.hooksPath` is set globally on the host rather than in the repo, and so on. Read diffs and run project commands in the VM.
- **A planted `.mcp.json` no longer widens the allowlist by itself.** Hosts from the project's `.mcp.json` need your approval, once per VM. See [mcp-servers](mcp-servers.md). Read the host name before you answer `y`.
- **git commands that write `.git/config` fail in the VM**: `push -u`, `remote add`, branch tracking, `gh pr checkout`, `submodule init`. Use `git push origin HEAD`.
- **Mounting a parent of several projects** (like `~/Documents/claude`) exposes all of them. Protection covers configs found up to depth 6, and skips folders named `node_modules`, `.venv`, `venv`, `target` and `dist`.
- **Pinning uses many mounts**: one per folder level above each protected file. They are VM-side only.
- Bind mounts need root in the VM. The protection holds only while `agent` has no sudo.
