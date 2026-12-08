---
title: Provisioning
sources: [lib/setup.sh, lib/start.sh, templates/aibox.yaml, tests/test_setup.bats]
updated: 2026-12-08
---

# Provisioning (`_provision_vm`)

`setup` builds one Bash script on the host and pipes it into `vm_exec … bash`. It runs as the
runtime's default user, with `sudo` where needed. **Provisioning runs before `_secure_vm`**, so it
has unrestricted network access, and on OrbStack the host isn't hidden yet (`_setup_orbstack` no
longer isolates early). Only the default user runs during this phase; `agent` runs nothing until
`_secure_vm` has finished. Anything installed later from inside the VM must be on the allowlist.

## Steps, in order

1. `apt-get update` and base tools: `curl git build-essential ca-certificates iptables`.
2. GitHub CLI from `cli.github.com`'s apt repo. Creates `agent` if it's missing (the Lima path) and configures the gh git credential helper for `agent`.
3. Languages, if set:
   - **node**: NodeSource `setup_<ver>.x` + `nodejs`.
   - **python**: `apt install python3 python3-pip python3-venv`, then `python<ver>` as well if that Ubuntu release packages it. Otherwise it prints which version you got and carries on (it used to fail the whole setup).
   - **go**: tarball from `go.dev/dl` into `/usr/local/go`, for the VM's architecture, with PATH set in `/etc/profile.d/go.sh` and `go`/`gofmt` linked into `/usr/local/bin` (non-login `exec` shells don't read profile.d). A version like `1.22` becomes `1.22.0`: Go's download names always have three parts, and `go1.22.linux-arm64.tar.gz` is a 404.
   - **rust**: rustup run as `agent` (`sudo -u agent -H`), so it lands in `/home/agent/.cargo`. PATH is set in `/etc/profile.d/cargo.sh` **(unverified that non-login `exec` commands find `cargo`; use `aibox exec bash -lc …` if not)**.
4. Agents: `claude` → `sudo npm install -g @anthropic-ai/claude-code`. Failure is swallowed. Any other agent name just prints "manual installation required".
5. `extra_packages` via apt.
6. `post_install`: the file's **contents are inlined** into the script. The path is relative to the directory of `aibox.yaml`. It is refused if it's a symlink or outside the project (`config_path_safe`), because otherwise an agent-edited `aibox.yaml` could copy any host file into the VM. The script itself is **read-only inside the VM** ([host-protection](host-protection.md)): it runs with sudo rights before the host is hidden, so an agent that could edit it would own the next VM.

Any failure exits 3 with "Provisioning failed".

## Images

- OrbStack: `orb create ubuntu <vm>` (whatever OrbStack's default Ubuntu release is).
- Lima: Ubuntu 22.04 arm64 cloud image. The generated config goes into a `mktemp -d` folder and is deleted after creation.

## Updating tools in an existing VM

**Claude Code is auto-updated on every `aibox start`** (`_update_claude_code` in `lib/start.sh`,
PR #15). It runs only if `claude` is in `provision.agents` and `provision.auto_update` isn't
`false`. The steps:

1. Read `claude --version` in the VM. If it's missing, skip silently.
2. Fetch the `latest` version from the npm registry **on the host** (`curl -m 5`). If that fails, print "couldn't check for updates".
3. If the versions differ, run `sudo npm install -g @anthropic-ai/claude-code@<latest>` as the default user. This works after `_secure_vm` because `registry.npmjs.org` is in the default allowlist.

aibox does this because Claude Code is installed globally as root, so the unprivileged `agent` can't
self-update. Update failures are warnings.

Nothing else updates automatically. There is no `aibox provision` command. Use `aibox exec` within
the allowlist, or `teardown` and `setup` again.
