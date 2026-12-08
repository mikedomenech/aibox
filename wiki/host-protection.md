---
title: Protecting the host from agent-written code
sources: [lib/protect.sh, lib/config.sh, lib/exec.sh, lib/start.sh, tests/test_protect.bats, tests/test_isolation.bats]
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
| `aibox.yaml` | aibox on the host: `env_file`/`post_install` could point at `~/.ssh/id_rsa` and copy it into the VM, and `project_path` could mount more | Read-only in the VM, plus host-side path checks |
| `.aibox-env` | aibox on the host. A planted `PATH=` once ran a fake `orb`. It also holds secrets | Hidden in the VM, plus host-side name checks, plus scoped env |
| aibox's own source | Runs on the host | Warning only. Use the installed copy |

## VM side: `apply_project_protection` (`lib/protect.sh`)

A root script (`_PROTECT_SCRIPT`) runs in the VM on every `start` (through `_secure_vm`) and on
**every `exec`**, so repos created since the last command are covered.

- It scans each **root**: `/workspace` plus the mirrored paths from `project_mirrors` (a read-only bind covers one mount point, so a file reachable through `/workspace` and a mirror is protected at both; see [worktrees](worktrees.md)). It finds `.git` dirs under each root (maxdepth 6, so worktrees kept in `.worktrees/<repo>/<branch>` are reached; pruning `node_modules`, `.venv`, `venv`, `target` and `dist`). For each one it protects `hooks/`, every `config` and `config.worktree` (including submodules under `modules/` and `worktrees/`), and a `core.hooksPath` dir.
- It finds `aibox.yaml` (read-only), `.aibox-env` (hidden), `.claude/settings.json`, `.claude/settings.local.json` and `.mcp.json` (read-only), plus a custom `env_file` passed as an extra arg (hidden).
- Read-only means `mount --bind p p && mount -o remount,bind,ro p`. Hidden means binding an empty root-owned mode-000 file (`/var/lib/aibox/empty`) over the file. Already-mounted paths are skipped. A bound file can't be deleted or renamed (EBUSY), so the agent can't swap it for a symlink.
- It **verifies** each read-only path by its mount flags (`findmnt --mountpoint`, must include `ro`), and hidden files as `agent` with `test -r`. It exits 1 if anything is still writable or readable. (`test -w` was used until 2026-12-08, but on OrbStack's virtiofs it reports read-only binds as writable, so `setup`/`start` always failed.) `_secure_vm` exits 3. `exec` refuses to run the command.
- It prints `repos=N paths=M`. `start` shows "✓ Host-run files protected — N git repo(s)".

Config: `protect.git` (default `true`) and `protect.claude_settings` (default `true`).
`aibox.yaml` and `.aibox-env` are always protected.

## Host side: aibox treats project files as untrusted (`lib/config.sh`)

- `config_path_safe` refuses a path that is a **symlink** or resolves (with `cd -P`) **outside the config file's directory**. It is used by `config_env_file`, which every reader of `env_file` goes through (exec, start, github, the auth check), and by `post_install` in setup.
- `env_name_allowed` rejects invalid names, plus `PATH HOME USER LOGNAME SHELL IFS ENV BASH_ENV SHELLOPTS BASHOPTS PS4 PROMPT_COMMAND CDPATH GLOBIGNORE TMPDIR ORBENV`, and `LD_*`, `DYLD_*`, `BASH_FUNC_*` and `ORB_*`. It's used in exec and in `_inject_env_vars`.
- `cmd_exec` no longer `export`s `.aibox-env` values into its own process. It runs `env K=V … ORBENV=… "$(command -v orb)" run …`, with `orb` resolved before any project values apply.
- `warn_if_aibox_in_project` warns on start when `AIBOX_DIR` is inside the project.

## Known limits

- **New files aren't covered until the next `exec` or `start`.** A long-running `aibox exec claude` session can `git init` a repo or create a `.claude/settings.json` and use it within that session. The host would run it if you use it before the next aibox command.
- **Project content is still code the agent wrote**: npm scripts, Makefiles, `.envrc` (direnv re-prompts after changes), `.vscode` tasks, `.husky` scripts when `core.hooksPath` is set globally on the host rather than in the repo, and so on. Read diffs and run project commands in the VM.
- **A planted `.mcp.json` widens the allowlist.** If no `.mcp.json` exists, the agent can create one with an HTTP server URL. The next `start` (with `allow_mcp_servers`) adds that host to the network allowlist, which is an exfiltration path **(open)**.
- **git commands that write `.git/config` fail in the VM**: `push -u`, `remote add`, branch tracking, `gh pr checkout`, `submodule init`. Use `git push origin HEAD`.
- **Mounting a parent of several projects** (like `~/Documents/claude`) exposes all of them. Protection covers configs found up to depth 4.
- Bind mounts need root in the VM. The protection holds only while `agent` has no sudo.
