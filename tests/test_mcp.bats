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
