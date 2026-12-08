---
title: Testing
sources: [tests/test_helper.bash, tests/test_setup.bats, tests/test_isolation.bats, tests/test_network.bats, tests/test_resources.bats, tests/test_github.bats, tests/test_mcp.bats, tests/test_protect.bats]
updated: 2026-12-08
---

# Testing

The test framework is [bats-core](https://github.com/bats-core/bats-core) (`brew install bats-core`).

```bash
bats tests/                  # everything
bats tests/test_mcp.bats     # one file
```

## Helpers (`tests/test_helper.bash`)

- `setup_test_project` / `teardown_test_project` create and remove a temp project dir and `cd` into it.
- `init_test_project` runs the above plus `aibox init --force`.
- `require_runtime` **skips** the test if neither `orb` nor `limactl` is installed.
- `require_running_vm` skips unless `aibox status --json` finds a VM.

## Two kinds of tests

- **Pure-host tests** run anywhere with bats: init, config parsing, GitHub token resolution, MCP host extraction (via `AIBOX_CLAUDE_JSON`; this needs macOS `osascript`), help text, and `test_protect.bats`. That file covers VM naming, exact VM lookups with a fake `orb`, env-file path and name checks, IPv4 and IPv6 rule generation (policy before flush, resolver-only DNS, rejected hosts and ports), history folder seeding, config registration, paths relative to the config, numeric validation, profile.d quoting, and what the Claude sync leaves out. `test_mcp.bats` also covers host-name filtering and `.mcp.json` approval.
- **VM tests** need a real runtime. They create a VM per test file (slow, minutes) and tear it down. They cover filesystem isolation and host-run file protection (`test_isolation.bats`: `.git/config`, hooks, `.aibox-env`, `aibox.yaml`, VM-local `~/.claude`, IPv6, renaming a protected file's folder, hook scripts, symlinks planted in the agent's home, the boot lockdown across `orb restart`, a planted config in a subfolder), network (`test_network.bats`) and resources.

On Linux or CI without a runtime, VM tests show up as skipped, not passed. Read the summary.

## Expectations for changes

- New config keys or parsing: add a pure-host test.
- Changes to isolation or network code: run the matching VM test file on OrbStack locally before you open a PR, and say so in the PR.
- bats gotcha: a bare `! cmd` line doesn't fail a test. Write `! cmd || false`.
- There is no CI and no shellcheck run configured. The plan called for `shellcheck`, so run it by hand (`shellcheck bin/aibox lib/*.sh`) **(unverified whether it's currently clean)**.
