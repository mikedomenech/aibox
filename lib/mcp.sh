#!/usr/bin/env bash
# mcp.sh — Allow the agent to reach the remote MCP servers configured in Claude Code
#
# With network.allow_mcp_servers: true, aibox reads the HTTP/SSE MCP servers from:
#   - ~/.claude.json  (user-level "mcpServers", and "projects[<project path>].mcpServers")
#   - <project>/.mcp.json  (project-scoped servers)
# and adds their host:port to the VM's network allowlist.
#
# claude.ai connectors (Notion, etc.) are proxied through api.anthropic.com, which is
# already allowed. Local stdio MCP servers run inside the VM and need no network rule.

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"

mcp_allow_enabled() {
    local config_file="$1"
    [[ "$(parse_config "${config_file}" "network.allow_mcp_servers" "false")" == "true" ]]
}

# Print unique host:port pairs for remote MCP servers (one per line).
# $2 selects the source: user (~/.claude.json, which the agent can't write), project
# (<project>/.mcp.json, which the agent can create or edit) or all.
# Uses JavaScript for Automation (built into macOS) to parse JSON — no extra deps.
# Host names are limited to letters, digits, dots and hyphens: they end up in iptables
# commands and in terminal output.
mcp_server_hosts() {
    local project_path="$1" source="${2:-all}"
    local claude_json="${AIBOX_CLAUDE_JSON:-${HOME}/.claude.json}"
    local project_mcp="${project_path}/.mcp.json"

    command -v osascript &>/dev/null || return 0

    osascript -l JavaScript - "${claude_json}" "${project_mcp}" "${project_path}" "${source}" 2>/dev/null <<'JXA' || true
ObjC.import('Foundation');
function readJson(path) {
    const s = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
    if (s.isNil()) return null;
    try { return JSON.parse(s.js); } catch (e) { return null; }
}
function run(argv) {
    const [claudeJson, projectMcp, projectPath, source] = argv;
    const servers = [];
    if (source !== 'project') {
        const user = readJson(claudeJson);
        if (user) {
            Object.values(user.mcpServers || {}).forEach(s => servers.push(s));
            const proj = (user.projects || {})[projectPath];
            if (proj) Object.values(proj.mcpServers || {}).forEach(s => servers.push(s));
        }
    }
    if (source !== 'user') {
        const project = readJson(projectMcp);
        if (project) Object.values(project.mcpServers || {}).forEach(s => servers.push(s));
    }

    const out = new Set();
    servers.forEach(s => {
        const m = /^(https?):\/\/([a-z0-9]([a-z0-9.-]*[a-z0-9])?)(?::(\d{1,5}))?(?:[\/?#]|$)/i.exec((s && s.url) || '');
        if (m) out.add(m[2].toLowerCase() + ':' + (m[4] || (m[1].toLowerCase() === 'https' ? '443' : '80')));
    });
    return Array.from(out).join('\n');
}
JXA
}

# Hosts from the project's .mcp.json are allowed only after you approve them, once per VM.
# The agent can write that file, so without this it could add any host:port to its own
# network allowlist. Approvals live on the host, outside the VM's reach.
mcp_approved_file() {
    echo "$(vm_state_dir "$1")/mcp-approved"
}

# Ask about project MCP hosts not approved yet. Without a terminal they stay blocked.
# seed=1 (setup: no agent has run in this VM yet) approves what is there without asking.
mcp_review_project_hosts() {
    local vm_name="$1" project_path="$2" seed="${3:-0}"
    local file hosts h answer
    file=$(mcp_approved_file "${vm_name}")
    hosts=$(mcp_server_hosts "${project_path}" project)
    [[ -n "${hosts}" ]] || return 0
    mkdir -p "$(dirname "${file}")" && touch "${file}"
    while IFS= read -r h; do
        [[ -n "${h}" ]] || continue
        grep -qxF "${h}" "${file}" && continue
        if [[ "${seed}" == 1 ]]; then
            echo "${h}" >> "${file}"
        elif [[ -t 0 && -t 2 ]]; then
            read -rp "  .mcp.json adds the MCP server ${h}. Let the agent reach it? [y/N] " answer < /dev/tty || answer=""
            if [[ "${answer}" == [yY] || "${answer}" == [yY][eE][sS] ]]; then
                echo "${h}" >> "${file}"
            else
                log_warn "MCP server ${h} stays blocked"
            fi
        else
            log_warn "MCP server ${h} from .mcp.json is not approved; it stays blocked. Run 'aibox start' in a terminal to approve it."
        fi
    done <<< "${hosts}"
}

# What the network allowlist gets: user-level servers, plus approved project servers.
mcp_allowed_hosts() {
    local vm_name="$1" project_path="$2" file h
    file=$(mcp_approved_file "${vm_name}")
    {
        mcp_server_hosts "${project_path}" user
        if [[ -f "${file}" ]]; then
            while IFS= read -r h; do
                [[ -n "${h}" ]] && grep -qxF "${h}" "${file}" && echo "${h}"
            done <<< "$(mcp_server_hosts "${project_path}" project)"
        fi
    } | awk 'NF && !seen[$0]++'
}
