#!/usr/bin/env bats
# test_mcp.bats — MCP server allowlist extraction (no VM required)

load test_helper

setup() {
    setup_test_project
    LIB_DIR="${AIBOX_DIR}/lib"
    source "${LIB_DIR}/common.sh"
    source "${LIB_DIR}/mcp.sh"
    export AIBOX_CLAUDE_JSON="${TEST_PROJECT_DIR}/claude.json"
}

teardown() {
    teardown_test_project
}

@test "allow_mcp_servers defaults to off" {
    printf 'network:\n  allow_defaults: true\n' > aibox.yaml
    run mcp_allow_enabled aibox.yaml
    [ "$status" -ne 0 ]
}

@test "allow_mcp_servers: true is detected" {
    printf 'network:\n  allow_defaults: true\n  allow_mcp_servers: true\n' > aibox.yaml
    run mcp_allow_enabled aibox.yaml
    [ "$status" -eq 0 ]
}

@test "extracts user, project and .mcp.json servers; skips stdio; dedupes" {
    cat > "${AIBOX_CLAUDE_JSON}" <<JSON
{
  "mcpServers": {
    "a": {"type": "http", "url": "https://mcp.example.com/mcp"},
    "b": {"type": "stdio", "command": "npx", "args": ["foo"]},
    "dup": {"type": "sse", "url": "https://MCP.example.com/sse"}
  },
  "projects": {
    "${TEST_PROJECT_DIR}": {"mcpServers": {"c": {"type": "http", "url": "http://internal.test:8080/mcp"}}},
    "/other/project": {"mcpServers": {"d": {"type": "http", "url": "https://not-this.test/mcp"}}}
  }
}
JSON
    printf '{"mcpServers": {"e": {"type": "http", "url": "https://proj.example.org/mcp"}}}' > .mcp.json
    run mcp_server_hosts "${TEST_PROJECT_DIR}"
    [ "$status" -eq 0 ]
    [ "$(echo "$output" | sort | tr '\n' ' ')" = "internal.test:8080 mcp.example.com:443 proj.example.org:443 " ]
}

@test "missing or invalid config gives no output and no error" {
    echo "not json" > "${AIBOX_CLAUDE_JSON}"
    run mcp_server_hosts "${TEST_PROJECT_DIR}"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "host names that are not plain DNS names are dropped" {
    cat > "${AIBOX_CLAUDE_JSON}" <<'JSON'
{"mcpServers": {
  "esc": {"type": "http", "url": "https://evil\\033[2K.example.com/mcp"},
  "sh":  {"type": "http", "url": "https://a.example.com;id/mcp"},
  "opt": {"type": "http", "url": "https://-t.example.com/mcp"},
  "ok":  {"type": "http", "url": "https://good.example.com:8443/mcp"}
}}
JSON
    run mcp_server_hosts "${TEST_PROJECT_DIR}"
    [ "$output" = "good.example.com:8443" ]
}

@test ".mcp.json hosts need approval; ~/.claude.json hosts do not" {
    export AIBOX_DATA_DIR="${TEST_PROJECT_DIR}/data"
    printf '{"mcpServers": {"a": {"type": "http", "url": "https://user.example.com/mcp"}}}' > "${AIBOX_CLAUDE_JSON}"
    printf '{"mcpServers": {"e": {"type": "http", "url": "https://planted.example.org/mcp"}}}' > .mcp.json

    # No terminal: the project host stays blocked
    mcp_review_project_hosts aibox-t-1 "${TEST_PROJECT_DIR}" 2>/dev/null < /dev/null
    [ "$(mcp_allowed_hosts aibox-t-1 "${TEST_PROJECT_DIR}")" = "user.example.com:443" ]

    # setup seeds what is already there
    mcp_review_project_hosts aibox-t-1 "${TEST_PROJECT_DIR}" 1
    [ "$(mcp_allowed_hosts aibox-t-1 "${TEST_PROJECT_DIR}" | sort | tr '\n' ' ')" = "planted.example.org:443 user.example.com:443 " ]

    # An approved host that is no longer in .mcp.json is not allowed
    rm .mcp.json
    [ "$(mcp_allowed_hosts aibox-t-1 "${TEST_PROJECT_DIR}")" = "user.example.com:443" ]
}
