# aibox

VM isolation for AI coding agents on macOS. Run Claude, Cursor, or other AI agents inside a sandboxed Linux VM with network allowlisting and filesystem isolation.

## Why

AI coding agents need broad system access to be useful — shell, filesystem, network. But giving an agent unrestricted access to your host machine is risky. aibox creates an isolated VM where agents can work freely without accessing your SSH keys, credentials, or host filesystem.

## Quick Start

```bash
# Install (requires OrbStack or Lima)
git clone <aibox-repo-url> aibox
cd aibox && ./install.sh

# Authenticate (one-time, on the host)
claude login

# In your project directory
aibox init          # creates aibox.yaml
aibox setup         # creates and provisions the VM
aibox start         # starts VM and syncs credentials
aibox exec claude   # run Claude Code inside the VM
```

`aibox start` automatically copies your OAuth credentials from the macOS Keychain into the VM, so Claude Code works without any API key setup.

## How It Works

aibox creates a lightweight Linux VM (via OrbStack or Lima), mounts only your project directory, provisions the tools you need, and applies iptables-based network rules so the agent can only reach allowlisted hosts.

```
┌─────────────────────────────────────────┐
│  Host (macOS)                           │
│                                         │
│  ~/.ssh/  ✗ blocked                     │
│  ~/Documents/  ✗ blocked                │
│                                         │
│  ┌───────────────────────────────────┐  │
│  │  aibox VM (Linux)                 │  │
│  │                                   │  │
│  │  /workspace  ← project mounted    │  │
│  │                                   │  │
│  │  Network: allowlist only          │  │
│  │   ✓ github.com                    │  │
│  │   ✓ registry.npmjs.org            │  │
│  │   ✓ api.anthropic.com             │  │
│  │   ✗ everything else               │  │
│  └───────────────────────────────────┘  │
└─────────────────────────────────────────┘
```

## Configuration

Drop an `aibox.yaml` in your project root (or run `aibox init`):

```yaml
resources:
  cpu: 4
  memory: 4096
  disk: 20

network:
  allow_defaults: true    # npm, pypi, github, anthropic API, etc.
  allow_mcp_servers: true # remote MCP servers configured in Claude Code
  # allow_web: true       # any host on ports 80/443 (off by default)
  # allow:
  #   - host: "my-api.company.com"
  #     port: 443

env:
  pass_through:
    - ANTHROPIC_API_KEY   # optional — OAuth is synced automatically
  static:
    TERM: "xterm-256color"

provision:
  languages:
    node: "22"
    # python: "3.12"
    # go: "1.22"
  agents:
    - claude
```

### Network Defaults

When `allow_defaults: true`, these hosts are reachable:

| Host | Purpose |
|------|---------|
| registry.npmjs.org | npm packages |
| pypi.org, files.pythonhosted.org | Python packages |
| github.com (443 + 22), api.github.com, cli.github.com, raw/objects.githubusercontent.com | Git + GitHub API + gh + content |
| api.anthropic.com | Claude API |
| deb.nodesource.com | Node.js install |
| go.dev | Go install |
| sh.rustup.rs, static.rust-lang.org | Rust install |

Everything else is blocked: the iptables OUTPUT chain has policy DROP, for every protocol. DNS is allowed only to the resolvers the VM is configured with.

Set `allow_web: true` to let the agent reach **any** host on ports 80 and 443 (for web
browsing, docs and arbitrary APIs). Other ports stay blocked. This also lets the agent send
project data to any website, so enable it only when you need it.

### MCP Servers

```yaml
network:
  allow_mcp_servers: true
```

aibox reads the remote (HTTP/SSE) MCP servers you've configured in Claude Code — user-level servers in `~/.claude.json` and project servers in `.mcp.json` — and adds them to the allowlist on every `start`. Servers from the project's `.mcp.json` need your approval first: the agent can edit that file, so `aibox start` asks once about each new host (those present at `setup` are accepted). Their OAuth logins are synced along with your Claude credentials. claude.ai connectors (Notion, etc.) already work through `api.anthropic.com`; local stdio servers run inside the VM and need no rule.

### Host Services

Expose host ports to the VM (e.g., local databases):

```yaml
network:
  host_services:
    - port: 5432
      description: "PostgreSQL"
    - port: 3000
      description: "Dev server"
```

## Commands

| Command | Description |
|---------|-------------|
| `aibox init` | Generate `aibox.yaml` in current directory |
| `aibox setup` | Create and provision a new VM |
| `aibox start` | Start an existing VM |
| `aibox stop` | Stop the running VM |
| `aibox status` | Show VM status and configuration |
| `aibox exec <cmd>` | Execute a command inside the VM |
| `aibox teardown` | Destroy the VM and free resources |
| `aibox trust-config` | Accept the `aibox.yaml` found here as the VM's config (after you move it) |

### Examples

```bash
aibox exec claude "fix the failing tests"
aibox exec bash                    # interactive shell
aibox exec npm test                # run tests in sandbox
aibox status                       # check VM state
aibox stop && aibox teardown       # clean up
```

Commands other than `init` use the nearest `aibox.yaml` in the current folder or a parent (like
git does with `.git`), and `exec` starts in the matching folder inside the VM. Put `aibox.yaml`
at the top of a folder of repos to give them all one VM.

### Git worktrees (OrbStack)

Run aibox from a linked worktree (`git worktree add`) and it uses the main checkout's VM. git
works inside the VM, and several worktrees can run agents at the same time. Worktrees kept inside
a folder with its own `aibox.yaml` (e.g. `.worktrees/<repo>/<branch>`) work too. `.git/config`
stays read-only in the VM, so push with `git push origin HEAD` rather than `git push -u`. Lima
doesn't support worktrees.

## Prerequisites

One of:
- [OrbStack](https://orbstack.dev/) (recommended) — `brew install orbstack`
- [Lima](https://lima-vm.io/) — `brew install lima`

## Authentication

Claude Code inside the VM can't open a browser or access the macOS Keychain, so OAuth login doesn't work directly.

aibox handles this automatically:

1. Run `claude login` on the host (one-time)
2. `aibox start` reads the OAuth token from the macOS Keychain and writes it into the VM's own `~/.claude/.credentials.json` (mode 600). It is never written to a file on your Mac.
3. It also copies your Claude Code configuration (settings, plugins, commands, `~/.claude.json`) into the VM. This copy is one-way: changes made inside the VM stay there.

Run `aibox start` again if the token expires. You can also set `ANTHROPIC_API_KEY` via environment pass-through or `.aibox-env` instead. With Lima the OAuth copy is untested.

**Conversation history (`/resume`) and memory** from the VM are kept on your Mac in `~/.aibox-data/history/<vm>/` (OrbStack). Claude on your Mac never reads that folder, so the agent writing there can't affect host sessions. It survives `aibox teardown`. The first `start` copies in your existing history for `/workspace` paths; if the VM is already running, aibox restarts it once to attach the folder. With Lima, history lives on the VM's disk and is lost on teardown.

To use your Mac's own `~/.claude/projects` instead (OrbStack only):

```yaml
claude:
  share_history: true   # the agent can then write transcripts and memory that host sessions read
```

### GitHub

`gh` and git (over HTTPS, via `gh auth git-credential`) inside the VM authenticate with `GH_TOKEN`. Pick one:

1. **Scoped token (recommended):** create a [fine-grained token](https://github.com/settings/personal-access-tokens) limited to the repos the agent should touch and add `GH_TOKEN=...` to `.aibox-env`.
2. **Reuse your host login:** set this in `aibox.yaml` (OrbStack only):
   ```yaml
   github:
     use_host_token: true
   ```
   `aibox exec` reads `gh auth token` on the host each time, so it never goes stale and is never written to disk. The agent gets the same GitHub access you have.

`aibox start` checks the token against GitHub and warns if it has expired or been revoked.

## Security Model

**What's isolated:**
- Host filesystem — only the project directory is mounted
- Network — default-deny with allowlist
- Environment — only explicitly listed env vars are passed through

**What's shared:**
- CPU/memory within configured limits
- DNS resolution (required for allowlisted hosts)
- Project directory (read-write mount)
- A one-way copy of your Claude Code configuration and login (see Authentication)

**Files your Mac runs.** The project directory is shared read-write, and some files in it are run or read by your Mac, not the VM. Inside the VM, aibox makes these read-only (or hides them) on every `start` and `exec`, so the agent can't plant code that later runs on the host:

| File | Why |
|------|-----|
| `.git/config`, `.git/hooks`, a `core.hooksPath` dir | git on the host runs hooks and `core.fsmonitor` |
| `.claude/settings*.json`, `.mcp.json` | Claude Code on the host runs their hooks and MCP commands |
| Scripts that `.claude/settings*.json` hooks run | same, when they are files in the project |
| `aibox.yaml` (read-only), `.aibox-env` (hidden) | read by aibox on the host; `.aibox-env` holds secrets |
| A `provision.post_install` script | run by `aibox setup` with sudo rights in the next VM you create |

The folders above these files (`.git`, `.claude`, and their parents up to the project root) can't be renamed or deleted in the VM, so a protected file can't be swapped out by moving its folder. Moving files across one of those folder boundaries with `rename(2)` fails there (`mv` copies instead).

**One config per VM.** aibox finds `aibox.yaml` by walking up from where you are. It records which file a VM was set up with and refuses any other, so an `aibox.yaml` the agent drops in a subfolder is not used. If you move the config yourself, run `aibox trust-config`.

**Nothing of the agent's runs at VM boot.** The filesystem and network protections are applied by aibox from your Mac and don't survive a reboot. So the agent user can't have cron or `at` jobs or lingering systemd user services, and the VM boots with a closed network until the next `aibox start` or `exec`.

**What the VM gets from `~/.claude`.** Settings, plugins, commands, skills and your login. Not your prompt history (`history.jsonl`), sessions, or the entries for other projects in `~/.claude.json`.

On the host, aibox also refuses an env file that is a symlink or outside the project, and env vars like `PATH`, `BASH_ENV` or `DYLD_*`. With git protection on, commands that write `.git/config` fail in the VM (`git push -u`, `git remote add`); use `git push origin HEAD`, or turn it off:

```yaml
protect:
  git: true              # .git/config + hooks
  claude_settings: true  # .claude/settings*.json and .mcp.json
```

Anything else you run on your Mac from an agent-edited project (npm scripts, Makefiles, `.envrc`, editor tasks) is code the agent wrote. Read the diff first, or run it in the VM (`aibox exec npm test`). Mount a single project, not a folder of projects. Don't run aibox itself from a directory the agent can edit: use the installed copy (`./install.sh`) and review changes before reinstalling.

## Known Limitations

- macOS only (Apple Silicon and Intel)
- OrbStack mounts the host filesystem (`/mnt/mac`, `/Users`, …) into every machine and re-creates those mounts on each boot. aibox hides them behind empty tmpfs overlays and re-applies (and verifies) them on every `start` and `exec`, so a VM that OrbStack restarted on its own is re-secured before any command runs. A process with root in the VM could still unmount them; the agent user has no sudo. Use Lima for stronger isolation.
- Git worktrees need OrbStack. To mount them, aibox keeps a root-only handle to the host mount (`/var/lib/aibox/host`); the agent user can't open it.
- Network rules use iptables (IPv4) and ip6tables (IPv6) inside the VM. Hostnames are resolved to IPv4 addresses on the host at every `start`; run `aibox start` again if a host's IPs change. DNS goes only to the VM's resolver, which still allows DNS tunneling through it.

## Contributing

Project knowledge (architecture, decisions, gotchas) lives in [`wiki/`](wiki/index.md) and is maintained alongside the code. Every change updates the relevant wiki pages; see [`CLAUDE.md`](CLAUDE.md). Check with `scripts/wiki-check.sh --branch`.

## License

MIT
