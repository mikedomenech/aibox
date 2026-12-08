---
title: Configuration (aibox.yaml)
sources: [lib/config.sh, lib/protect.sh, templates/aibox.yaml, lib/init.sh, specs/contracts/config-schema.md]
updated: 2026-12-08
---

# Configuration: `aibox.yaml`

Template: `templates/aibox.yaml`. `aibox init` copies it, optionally with a preset applied.

Which file: `--config <path>` if given, else the nearest `aibox.yaml` in the current directory
or a parent (`bin/aibox` → `_enter_config_dir`). When found this way, aibox runs from that file's
folder, so `project_path` and relative paths resolve from there (with `--config` they resolve from
the current directory). Put it at the top of a folder of repos to give them one VM;
`protect.*` then covers every repo and worktree in it, down to depth 6. See [worktrees](worktrees.md).

## Keys actually read by code

| Key | Default | Used by |
|-----|---------|---------|
| `runtime` | `auto` | all commands (`detect_runtime`) |
| `project_path` | `.` | all commands; VM name + mount source. Relative to the config file's folder |
| `resources.cpu` / `memory` / `disk` | 4 / 4096 / 20 | validated (digits only; 1–8, 512–16384, 5–100); **applied only on Lima** |
| `network.allow_defaults` | `true` | [network-isolation](network-isolation.md) |
| `network.allow_web` | `false` | [network-isolation](network-isolation.md) |
| `network.allow_mcp_servers` | `false` if absent (template sets `true`) | [mcp-servers](mcp-servers.md) |
| `network.allow[]` (`host`, `port`) | — | network rules, status. Host: letters, digits, `.`, `_`, `-`; port: digits. Others are skipped with a warning |
| `network.host_services[]` (`port`) | — | network rules, status |
| `env.pass_through[]`, `env.static{}` | — | [environment-variables](environment-variables.md) |
| `env_file` | `.aibox-env` | env, auth check, github. Refused if it's a symlink or outside the project (`config_env_file`) |
| `claude.share_history` | `false` | use the host's own `~/.claude/projects` for history instead of `~/.aibox-data/history/<vm>` (OrbStack). See [filesystem-isolation](filesystem-isolation.md) |
| `protect.git` | `true` | `.git/config` and hooks read-only in the VM. See [host-protection](host-protection.md) |
| `protect.claude_settings` | `true` | `.claude/settings*.json` and `.mcp.json` read-only in the VM |
| `github.use_host_token` | `false` | [github-access](github-access.md) |
| `provision.languages.node/python/go/rust` | template: node 22 | [provisioning](provisioning.md) |
| `provision.agents[]` | template: `claude` | provisioning (only `claude` is automated) |
| `provision.auto_update` | `true` | update Claude Code on every `start` ([provisioning](provisioning.md)) |
| `provision.extra_packages[]` | — | provisioning (apt) |
| `provision.post_install` | — | provisioning (script path relative to the yaml; refused if it's a symlink or outside the project; read-only in the VM) |

`description:` fields are ignored. `validate_config` only runs in `setup`.

**`aibox.yaml` is untrusted input.** It lives in the project, which the agent can write. Inside the VM it's read-only, but treat every path it names as hostile. See [host-protection](host-protection.md).

## The parser (`lib/config.sh`) and its rules

This is not a real YAML parser. It is awk line-matching. Configs must follow these rules:

- Top-level keys start at **column 0 and are lowercase** (`/^[a-z]/`).
- Children are indented **exactly 2 spaces**, grandchildren exactly 4. Tabs and other indent widths are silently ignored.
- `parse_config` supports at most 3 levels (`a.b.c`). Lists use `- item` at the expected indent.
- Inline comments are stripped, and surrounding quotes are removed.
- No flow syntax (`[a, b]`, `{k: v}`), no anchors, no multi-line strings.
- `parse_network_rules` pairs a `host:` with the **next** `port:` line, so keep the order host, then port.
- `parse_network_rules` and `parse_host_services` skip comment lines. Until 2026-12-08 `parse_host_services` matched `host_services:` anywhere in a line, so the template's commented example (`# host_services:` with ports 5432 and 3000) was read as real: every VM made from the template could reach those two ports on the Mac.
- `env.static` keys must start with an uppercase letter.

If you add a key: pick the narrowest existing helper (`parse_config`, `parse_config_list` or a
bespoke awk), add the key to the template, the README and this table, and add a bats test in
`tests/test_setup.bats` or nearby.

## Presets (`aibox init --preset`)

The preset name is checked before any file is written.
`node` (template as is), `python` (comment out node, enable python 3.12), `go`, `rust` (+8 GB
memory) and `fullstack` (node + python, 8 GB). These are implemented as `sed -i ''` (BSD sed)
edits of the template text. If you change the template's commented lines, the presets break.

## Spec drift

`specs/contracts/config-schema.md` predates the rename. Its `vm-config.yaml` and `.vm-env` became
`aibox.yaml` and `.aibox-env`. It also doesn't cover `github`, `allow_mcp_servers`, `allow_web`,
`post_install`, `auto_update`, `claude` or `protect`. This page is the current reference.
