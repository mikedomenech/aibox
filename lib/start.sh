#!/usr/bin/env bash
# start.sh — Start an existing VM and apply rules

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"
# shellcheck source=network.sh
source "${LIB_DIR}/network.sh"
# shellcheck source=github.sh
source "${LIB_DIR}/github.sh"

cmd_start() {
    local config_file="aibox.yaml"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --config) config_file="$2"; shift 2 ;;
            --help|-h)
                echo "Usage: aibox start [--config <path>]"
                exit 0
                ;;
            *) log_error "Unknown option: $1"; exit 1 ;;
        esac
    done

    require_config "${config_file}"

    local start_time
    start_time=$(date +%s)

    # Detect runtime
    local config_runtime
    config_runtime=$(parse_config "${config_file}" "runtime" "auto")
    local runtime
    runtime=$(detect_runtime "${config_runtime}") || exit 1

    # Get VM name
    local project_path
    project_path=$(parse_config "${config_file}" "project_path" ".")
    project_path="$(cd "${project_path}" && pwd)"
    local vm_name
    vm_name=$(get_vm_name "${project_path}")

    # Check VM exists
    if ! vm_exists "${vm_name}" "${runtime}"; then
        log_error "VM '${vm_name}' not found. Run 'aibox setup' first."
        exit 1
    fi

    # If already running (e.g. OrbStack started it on its own), still re-apply the
    # isolation and network rules — they don't survive a reboot.
    if vm_is_running "${vm_name}" "${runtime}"; then
        log_vm_header "${vm_name}" "${runtime}" running "Already running"
    else
        log_vm_header "${vm_name}" "${runtime}" starting "Starting…"
        case "${runtime}" in
            orbstack) orb start "${vm_name}" >/dev/null 2>&1 ;;
            lima)     limactl start "${vm_name}" >/dev/null 2>&1 ;;
        esac || {
            log_error "Failed to start VM"
            exit 3
        }
        # Health check — VM may be sluggish after laptop sleep/wake
        if ! vm_health_check "${vm_name}" "${runtime}"; then
            log_error "VM started but is not responding. Try: aibox teardown && aibox setup"
            exit 3
        fi
        log_check "VM started"
    fi

    _secure_vm "${vm_name}" "${runtime}" "${config_file}" "${project_path}"
    _sync_claude_credentials "${vm_name}" "${runtime}"
    _update_claude_code "${vm_name}" "${runtime}" "${config_file}"
    _inject_env_vars "${vm_name}" "${runtime}" "${config_file}"
    check_github_token "${config_file}"

    local elapsed=$(( $(date +%s) - start_time ))
    log_footer "Ready in $(format_duration ${elapsed})" "aibox exec claude"
}

# Apply filesystem isolation + network rules, then verify both. Exits if the VM
# can't be secured — never leave the agent running with host access.
_secure_vm() {
    local vm_name="$1" runtime="$2" config_file="$3" project_path="$4"

    if [[ "${runtime}" == "orbstack" ]]; then
        apply_fs_isolation "${vm_name}" "${project_path}" >/dev/null 2>&1 || true
        if ! check_fs_isolation "${vm_name}" "${runtime}"; then
            log_error "Filesystem isolation failed: the agent can still read host files."
            log_error "Try: aibox teardown && aibox setup"
            exit 3
        fi
        log_check "Filesystem isolated" "host files hidden"
    fi

    apply_network_rules "${vm_name}" "${runtime}" "${config_file}" >/dev/null
    if ! check_network_rules "${vm_name}" "${runtime}"; then
        log_error "Network rules are not in place."
        exit 3
    fi
    log_check "Network locked to allowlist"

    if mcp_allow_enabled "${config_file}"; then
        local mcp_hosts
        mcp_hosts=$(mcp_server_hosts "${project_path}" | sed 's/:443$//' | paste -sd, - | sed 's/,/, /g')
        if [[ -n "${mcp_hosts}" ]]; then
            log_check "MCP servers allowed" "${mcp_hosts}"
        fi
    fi
}

_inject_env_vars() {
    local vm_name="$1" runtime="$2" config_file="$3"

    local env_script="#!/bin/bash
# Set environment variables for aibox session
"
    local names=()

    # Pass-through vars from host env
    local passthrough_vars
    passthrough_vars=$(parse_env_passthrough "${config_file}")
    while IFS= read -r var_name; do
        [[ -z "${var_name}" ]] && continue
        local var_value="${!var_name:-}"
        if [[ -n "${var_value}" ]]; then
            env_script+="export ${var_name}='${var_value}'
"
            names+=("${var_name}")
        elif [[ "${var_name}" == "ANTHROPIC_API_KEY" && "${AIBOX_CLAUDE_SYNCED:-}" == "1" ]]; then
            : # Not needed — Claude login was synced from the Keychain
        else
            log_warn "${var_name} not set on host — skipped"
        fi
    done <<< "${passthrough_vars}"

    # Static env vars
    local static_vars
    static_vars=$(parse_env_static "${config_file}")
    while IFS= read -r kv; do
        [[ -z "${kv}" ]] && continue
        env_script+="export ${kv}
"
        names+=("${kv%%=*}")
    done <<< "${static_vars}"

    # Load from .aibox-env file
    local env_file
    env_file=$(parse_config "${config_file}" "env_file" ".aibox-env")
    if [[ -f "${env_file}" ]]; then
        local env_file_vars
        env_file_vars=$(load_env_file "${env_file}")
        while IFS= read -r kv; do
            [[ -z "${kv}" ]] && continue
            local key="${kv%%=*}"
            # With use_host_token, the host token is injected at exec time instead
            if [[ "${key}" == "GH_TOKEN" || "${key}" == "GITHUB_TOKEN" ]] && github_use_host_token "${config_file}"; then
                continue
            fi
            env_script+="export ${kv}
"
            names+=("${key}")
        done <<< "${env_file_vars}"
    fi

    # Write to /etc/profile.d for login shells
    # Non-login shells get env vars via ORBENV in exec.sh
    echo "${env_script}" | vm_exec "${vm_name}" "${runtime}" sudo bash -c "cat > /etc/profile.d/aibox-env.sh && chmod 644 /etc/profile.d/aibox-env.sh" 2>/dev/null || {
        log_warn "Could not inject environment variables to /etc/profile.d"
        return 0
    }
    if [[ ${#names[@]} -gt 0 ]]; then
        local joined
        joined=$(printf '%s, ' "${names[@]}")
        log_check "Environment" "${joined%, }"
    fi
}

# Keep Claude Code in the VM current. It's installed globally as root, so the
# unprivileged agent can't modify (or auto-update) it — aibox does it on start.
# Opt out with provision.auto_update: false
_update_claude_code() {
    local vm_name="$1" runtime="$2" config_file="$3"

    parse_config_list "${config_file}" "provision" "agents" | grep -x claude >/dev/null || return 0
    [[ "$(parse_config "${config_file}" "provision.auto_update" "true")" == "true" ]] || return 0

    local current latest
    current=$(vm_exec "${vm_name}" "${runtime}" claude --version 2>/dev/null | awk '{print $1}')
    [[ -n "${current}" ]] || return 0  # not installed (e.g. npm missing) — setup already warned

    latest=$(curl -s -m 5 https://registry.npmjs.org/@anthropic-ai/claude-code/latest 2>/dev/null |
        grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4 || true)
    if [[ -z "${latest}" ]]; then
        log_check "Claude Code" "${current} (couldn't check for updates)"
        return 0
    fi

    if [[ "${current}" == "${latest}" ]]; then
        log_check "Claude Code up to date" "${current}"
        return 0
    fi

    if vm_exec "${vm_name}" "${runtime}" sudo npm install -g --silent "@anthropic-ai/claude-code@${latest}" >/dev/null 2>&1; then
        log_check "Claude Code updated" "${current} → ${latest}"
    else
        log_warn "Claude Code ${current} is out of date (latest ${latest}); update failed"
    fi
}

_sync_claude_credentials() {
    local vm_name="$1"
    local runtime="$2"

    local claude_dir="${HOME}/.claude"
    local creds_file="${claude_dir}/.credentials.json"
    local keychain_service="Claude Code-credentials"
    local keychain_account
    keychain_account="$(whoami)"

    # Extract OAuth credentials from macOS Keychain
    local creds
    creds=$(security find-generic-password -s "${keychain_service}" -a "${keychain_account}" -w 2>/dev/null) || true

    if [[ -n "${creds}" ]]; then
        mkdir -p "${claude_dir}"
        if printf '%s' "${creds}" > "${creds_file}" && chmod 644 "${creds_file}"; then
            AIBOX_CLAUDE_SYNCED=1
            log_check "Claude login synced" "from Keychain"
        else
            log_warn "Failed to write Claude credentials to ${creds_file}"
        fi
    else
        log_warn "No Claude Code credentials found in Keychain. Run 'claude login' on the host first."
    fi

    # Host paths stored in Claude Code config (/Users/<user>/.claude/...) are made to
    # resolve inside the VM by apply_fs_isolation (see common.sh).

    # Copy ~/.claude.json into the VM so Claude Code skips onboarding.
    # This file lives outside ~/.claude/ so the bind mount doesn't cover it.
    # Patch installMethod to "npm" since Claude Code is installed via npm in the VM.
    local state_file="${HOME}/.claude.json"
    if [[ -f "${state_file}" ]]; then
        local patched
        patched=$(sed 's/"installMethod": *"[^"]*"/"installMethod": "npm"/' "${state_file}")
        case "${runtime}" in
            orbstack)
                printf '%s' "${patched}" | orb run -m "${vm_name}" sudo bash -c \
                    "cat > /home/agent/.claude.json && chmod 644 /home/agent/.claude.json && chown agent:agent /home/agent/.claude.json" \
                    2>/dev/null || true
                ;;
            lima)
                printf '%s' "${patched}" | limactl shell "${vm_name}" -- sudo bash -c \
                    "cat > /home/agent/.claude.json && chmod 644 /home/agent/.claude.json && chown agent:agent /home/agent/.claude.json" \
                    2>/dev/null || true
                ;;
        esac
    fi
}
