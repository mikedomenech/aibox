---
title: Environment variables
sources: [lib/start.sh, lib/exec.sh, lib/config.sh, lib/init.sh, .gitignore]
updated: 2026-12-04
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
2. **`ORBENV`** in `cmd_exec`. `orb run` doesn't start a login shell, so exec exports each `.aibox-env` key and each set pass-through var on the host, then passes the colon-separated name list in `ORBENV`, which OrbStack forwards. This was fixed in PR #9. An `/etc/environment` approach was tried and removed because it clobbered the file.

Consequences:

- **`env.static` values don't reach `aibox exec <cmd>` on OrbStack** unless the command starts a login shell (`bash -l`) **(unverified; inferred from the code paths)**.
- **On Lima, `ORBENV` does nothing**, so non-login `exec` commands may only see what `limactl shell` provides **(unverified)**.

## `.aibox-env` parsing

- `load_env_file` (start) skips blank lines and `#` lines and handles a missing final newline.
- exec additionally validates `KEY=VALUE` format and the key name (`^[A-Za-z_][A-Za-z0-9_]*$`), and warns on and skips bad lines.
- Values aren't unquoted or escaped. In profile.d they're written as `export KEY=value` verbatim, so values with spaces or shell metacharacters break the profile script. Pass-through values are single-quoted, so a value containing `'` breaks that line.

`aibox init` writes `.aibox-env.example` and makes sure `.aibox-env` is in `.gitignore`.
**Never commit or read `.aibox-env`.**
