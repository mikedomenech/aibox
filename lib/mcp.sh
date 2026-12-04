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
# Uses JavaScript for Automation (built into macOS) to parse JSON — no extra deps.
mcp_server_hosts() {
    local project_path="$1"
    local claude_json="${AIBOX_CLAUDE_JSON:-${HOME}/.claude.json}"
    local project_mcp="${project_path}/.mcp.json"

    command -v osascript &>/dev/null || return 0

    osascript -l JavaScript - "${claude_json}" "${project_mcp}" "${project_path}" 2>/dev/null <<'JXA' || true
ObjC.import('Foundation');
function readJson(path) {
    const s = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
    if (s.isNil()) return null;
    try { return JSON.parse(s.js); } catch (e) { return null; }
}
function run(argv) {
    const [claudeJson, projectMcp, projectPath] = argv;
    const servers = [];
    const user = readJson(claudeJson);
    if (user) {
        Object.values(user.mcpServers || {}).forEach(s => servers.push(s));
        const proj = (user.projects || {})[projectPath];
        if (proj) Object.values(proj.mcpServers || {}).forEach(s => servers.push(s));
    }
    const project = readJson(projectMcp);
    if (project) Object.values(project.mcpServers || {}).forEach(s => servers.push(s));

    const out = new Set();
    servers.forEach(s => {
        const m = /^(https?):\/\/([^\/:?#]+)(?::(\d+))?/i.exec((s && s.url) || '');
        if (m) out.add(m[2].toLowerCase() + ':' + (m[3] || (m[1].toLowerCase() === 'https' ? '443' : '80')));
    });
    return Array.from(out).join('\n');
}
JXA
}
