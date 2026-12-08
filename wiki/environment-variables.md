---
title: Environment variables
sources: [lib/start.sh, lib/exec.sh, lib/config.sh, lib/protect.sh, lib/init.sh, .gitignore]
updated: 2026-12-08
---

# Environment variables

The VM never inherits the host environment. Variables come from three places:

| Source | Config | Read when |
|--------|--------|-----------|
| Host env, by name | `env.pass_through: [NAME, …]` | start (written to profile.d) and exec (ORBENV) |
| Literal values | `env.static: {NAME: value}` | start only (profile.d) |
| File | `env_file:` (default `.aibox-env`) | start (profile.d) and exec (ORBENV) |

## Two delivery paths (and why)

1. **`/etc/profile.d/aibox-env.sh`**, written by `_inject_env_vars` on start. Only **login shells** source it.
2. **`ORBENV`** in `cmd_exec`. `orb run` doesn't start a login shell, so exec builds `env_pairs` from `.aibox-env` (and the host gh token), then runs `env "${env_pairs[@]}" ORBENV=<names> <orb path> run …`. OrbStack forwards the variables named in `ORBENV`. **Values are never exported into aibox's own host process**: before 2026-12-04 they were, so a planted `PATH=` changed which `orb` ran. Pass-through vars are already in the host env, so only their names are added. PR #9 introduced ORBENV. An `/etc/environment` approach was tried and removed because it clobbered the file.

Consequences:

- **`env.static` values don't reach `aibox exec <cmd>` on OrbStack** unless the command starts a login shell (`bash -l`) **(unverified; inferred from the code paths)**.
- **On Lima, `ORBENV` does nothing**, so non-login `exec` commands may only see what `limactl shell` provides **(unverified)**.

## `.aibox-env` parsing

- `load_env_file` (start) skips blank lines and `#` lines and handles a missing final newline.
- Both exec and start check `KEY=VALUE` format and `env_name_allowed`: a valid name, and not one of the host-affecting names such as `PATH`, `BASH_ENV`, `LD_*`, `DYLD_*` or `ORBENV`. They warn on and skip bad lines.
- The file path comes from `config_env_file`, which refuses symlinks and paths outside the project.
- Inside the VM the file is **hidden** (bound over by an empty mode-000 file), so the agent can't read your secrets or change them. See [host-protection](host-protection.md).
- Values are data. In profile.d every value (pass-through, static, env file) is written single-quoted by `_sh_quote`, so spaces, `$(…)` and `'` are literal, as they are on the ORBENV path. Before 2026-12-08 env-file values were written verbatim: an `.aibox-env` the agent created (when you had none) with `X=$(cmd)` ran `cmd` in every login shell, including the sudo-capable user's. Names in `env.pass_through` and `env.static` must be valid identifiers.
- A relative `env_file` is resolved against the config file's folder (`_config_relative`), so `--config` works from another directory.

`aibox init` writes `.aibox-env.example` and makes sure `.aibox-env` is in `.gitignore`.
**Never commit or read `.aibox-env`.**
