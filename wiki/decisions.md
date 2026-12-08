---
title: Decision log
sources: [specs/research.md, specs/plan.md]
updated: 2026-12-08
---

# Decision log

These are the decisions that shaped aibox and the reasons for them, newest first. Add an entry
whenever a change makes a non-obvious choice.

| Date | Decision | Why | Ref |
|------|----------|-----|-----|
| 2026-12-08 | **One registered config per VM**, stored on the host in `~/.aibox-data/vms/<vm>/config`; `aibox trust-config` to change it | aibox finds `aibox.yaml` by walking up, in a tree the agent can write. Recording the path was chosen over "always use the topmost config" because nested configs are legitimate (a repo with its own VM inside a workspace folder) | fix/review-hardening |
| 2026-12-08 | **Pin the folders above protected files** with self-binds, instead of making `.git` or `.claude` read-only as a whole | git must still write objects, refs and the index, and Claude writes other files in `.claude`. A mount point can't be renamed, which is all that's needed. Cost: `EXDEV` across those folders | fix/review-hardening |
| 2026-12-08 | **Keep the agent from running at boot** (cron/at allow-lists, no linger, masked user manager, closed network) rather than hiding the host at boot | Hiding needs the project, history and host-handle binds made first, and OrbStack mounts the host at a point in boot aibox can't order against. Denying the agent a way to run is independent of that timing | fix/review-hardening |
| 2026-12-08 | **Write into the agent's home as `agent`**, never as root | Root following an agent-planted symlink was a path to root in the VM. Dropping privilege removes the class instead of checking each path | fix/review-hardening |
| 2026-12-08 | **Project `.mcp.json` hosts need a one-time approval per VM**; `~/.claude.json` hosts don't | The agent can write the project file but not the one in your home. Asking once keeps `allow_mcp_servers` on by default in the template without leaving an exfiltration path | fix/review-hardening |
| 2026-12-08 | **OUTPUT policy DROP**, set before the flush, and DNS only to the VM's resolvers | Closes the open moment during every `start`, non-TCP/UDP protocols, and port 53 as a general channel. Costs outbound `ping` | fix/review-hardening |
| 2026-12-08 | **Worktrees via mirror mounts from a root-only host handle**, not a VM restart per worktree switch | Lets several worktrees run agents at once with no restart. Root in the VM could already reach the host by unmounting the tmpfs, so the handle gives root nothing new; `agent` can't traverse it (checked). Costs: more mounts to protect (every root) and OrbStack-only | feat/worktree-support |
| 2026-12-08 | Worktrees share the main checkout's VM; `aibox.yaml` is found in parent folders | One provisioned VM per repo, and one `aibox.yaml` can cover a folder of repos (a workspace) with commands run from any subfolder | feat/worktree-support |
| 2026-12-08 | `network.allow_web` opens TCP 80/443 to any host (v4 and v6), off by default, as a port rule rather than a host list | Agents need general web access (docs, WebFetch). Host allowlists can't express "the web", and IP snapshots break on CDNs. Other ports stay closed to limit what an open box can reach | #16 |
| 2026-12-06 | VM history lives in `~/.aibox-data/history/<vm>` (host, outside `~/.claude`), bound as `~/.claude/projects`, seeded once from `-workspace*`. One VM restart on upgrade | Keep `/resume` and memory across restarts and teardown without letting the agent write anything host Claude reads. Remounting can't reach the host once `/mnt/mac` is hidden, hence the restart | fix/security-gotchas |
| 2026-12-04 | **Treat project files as untrusted by the host.** Make `.git/config`/hooks, project Claude settings and `aibox.yaml` read-only, and hide `.aibox-env`, inside the VM on every start and exec. Host-side, refuse symlinked or out-of-project paths and host-affecting env names, and scope env to `orb` | A session inside aibox showed the agent could plant code the host runs later (git hooks, Claude hooks, a `PATH` hijack via `.aibox-env`). Read-only binds keep commits working. Opt-outs exist for git-config-writing workflows | fix/security-gotchas |
| 2026-12-04 | **VM-local `~/.claude`**: a one-way copy of config, the token written only in the VM. `share_history` opt-in | The host `~/.claude` bind was writable (host settings hooks). It also put the token in a mode-644 host file. Default off, because shared history lets the agent write memory that host sessions read | fix/security-gotchas |
| 2026-12-04 | IPv6 default-deny with REJECT, keeping ICMPv6 | IPv6 was unfiltered. REJECT gives a fast fallback to IPv4. ND needs ICMPv6 | fix/security-gotchas |
| 2026-12-04 | VM name gets a path hash, with a legacy-name fallback. Exact-match VM lookups | Same-named dirs shared a VM. Prefix matching would confuse the old and new names | fix/security-gotchas |
| 2026-12-04 | Adopt an LLM-maintained wiki (`wiki/`) with a mandatory update procedure and a Stop-hook staleness check | Keep the project's knowledge current as Claude makes most changes | this PR |
| 2026-12-04 | Auto-update Claude Code on `start` (opt out with `provision.auto_update: false`). Check the latest version on the host, install as root in the VM | Claude is installed globally as root, so `agent` can't self-update | #15 |
| 2026-12-04 | Allow remote MCP servers from Claude Code config (`network.allow_mcp_servers`), parsing JSON with JXA (`osascript`) | MCP servers failed inside the VM. JXA avoids a jq dependency on macOS | #14 |
| 2026-12-04 | `start` output becomes a labeled header + checklist + footer. Drop the status dot | Readability. The dot misaligned the header columns | #11, #12, #13 |
| 2026-12-04 | **Re-apply and verify isolation and network rules on every `start` and `exec`**, and stop putting tmpfs in fstab | OrbStack remounts the host after fstab and can boot VMs on its own. Old fstab entries never worked, so restarted VMs were unprotected | #11 |
| 2026-12-04 | `github.use_host_token` opt-in, with token validation on start, and gh as the git credential helper | Scoped PATs expire silently. Reusing the host login is convenient but broad, so it's opt-in | #11 |
| 2026-12-04 | `provision.post_install` script hook | It existed only in an installed copy. Upstreamed | #11 |
| 2026-04-01 | Deliver env to exec via `ORBENV`. Drop the `/etc/environment` writes | `orb run` uses non-login shells. Writing `/etc/environment` clobbered the file | #9 |
| 2026-03-30 | Symlink `/Users/<user>/.claude` → `/home/agent/.claude` on the tmpfs, dirs mode 111 | Plugin paths in Claude config are host-absolute | 6d26af4 |
| 2026-03-29 | Copy `~/.claude.json` into the VM, patching `installMethod` to `npm` | Skip onboarding. That file is outside the `~/.claude` bind mount | 1e38658, 7f95e1d |
| 2026-03-29 | Sync the OAuth token from the Keychain to `~/.claude/.credentials.json` (OrbStack only) | The VM has no Keychain or browser. Makes OAuth the primary auth path instead of an API key | #7, #8 |
| 2026-03-29 | Hide all OrbStack host paths (`/Users`, `/Volumes`, …), not just `/mnt/mac` | OrbStack also exposes the host at native macOS paths | #6 |
| 2026-03-29 | Allow `raw/objects.githubusercontent.com` | Plugin marketplace discovery failed | 1e44a8c |
| 2026-03-08 | Install `gh`, use HTTPS git, allow `github.com:22` | Avoid SSH keys in the VM | #2 |
| 2026-03-08 | Use OrbStack `host.internal` (v4 + v6) for host services, with the gateway as fallback | Gateway-only rules couldn't reach Postgres on the host | #1 |
| 2026-03-08 | **Resolve DNS on the host** and send literal IP rules | No `getent` on macOS, no `dig` in the VM, and quoting bugs in generated scripts | ca9ec04 |
| 2026-03-08 | Bind-mount `~/.claude` into the VM | Conversation history and `--resume` | ca9ec04 |
| 2026-03-08 | OrbStack primary, Lima fallback, no Docker | Speed and VirtioFS. Containers share the kernel | specs/research.md |
| 2026-03-08 | Default-deny iptables inside the VM rather than a host firewall | Simpler and portable across runtimes | specs/research.md |
| 2026-03-08 | Pure Bash + bats, YAML config parsed with awk | No dependencies on a fresh Mac | specs/plan.md |
| 2026-03-08 | Unprivileged `agent` user with no sudo runs everything | On OrbStack the overlays are only as strong as the lack of root | initial commit |
