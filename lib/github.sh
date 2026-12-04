#!/usr/bin/env bash
# github.sh — GitHub authentication for agents inside the VM
#
# Two ways to give the agent GitHub access:
#   1. GH_TOKEN in .aibox-env (recommended: a fine-grained token scoped to the repos
#      the agent should touch)
#   2. github.use_host_token: true in aibox.yaml — reuse the host's `gh auth token`
#      at exec time. Always fresh, never written to disk, but grants the agent the
#      same access your host gh login has.

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"

github_use_host_token() {
    local config_file="$1"
    [[ "$(parse_config "${config_file}" "github.use_host_token" "false")" == "true" ]]
}

# Print the host gh token (empty if gh is missing or not logged in)
github_host_token() {
    command -v gh &>/dev/null || return 0
    gh auth token 2>/dev/null || true
}

# Print the token the agent will get: host token if opted in, else GH_TOKEN /
# GITHUB_TOKEN from .aibox-env, else from the host environment if passed through.
github_effective_token() {
    local config_file="$1"

    if github_use_host_token "${config_file}"; then
        github_host_token
        return 0
    fi

    local env_file
    env_file=$(parse_config "${config_file}" "env_file" ".aibox-env")
    if [[ -f "${env_file}" ]]; then
        local line
        line=$(grep -E '^(GH_TOKEN|GITHUB_TOKEN)=' "${env_file}" | head -1 || true)
        if [[ -n "${line}" ]]; then
            echo "${line#*=}"
            return 0
        fi
    fi

    local var
    for var in GH_TOKEN GITHUB_TOKEN; do
        if parse_env_passthrough "${config_file}" | grep -x "${var}" >/dev/null && [[ -n "${!var:-}" ]]; then
            echo "${!var}"
            return 0
        fi
    done
}

# Check a token against the GitHub API. Prints the HTTP status (200 = valid, 401 = bad).
# The token is passed on stdin, never on the command line.
github_token_status() {
    local token="$1"
    printf 'Authorization: token %s\n' "${token}" |
        curl -sS -o /dev/null -w '%{http_code}' --max-time 10 -H @- https://api.github.com/user 2>/dev/null ||
        echo "000"
}

# Warn (don't fail) if the agent's GitHub token is missing or rejected.
check_github_token() {
    local config_file="$1"
    local token
    token=$(github_effective_token "${config_file}")

    if [[ -z "${token}" ]]; then
        if github_use_host_token "${config_file}"; then
            log_warn "github.use_host_token is on, but gh isn't logged in on the host. Run: gh auth login"
        fi
        return 0
    fi

    local status
    status=$(github_token_status "${token}")
    case "${status}" in
        200)
            if github_use_host_token "${config_file}"; then
                log_check "GitHub token valid" "host gh login"
            else
                log_check "GitHub token valid"
            fi
            ;;
        401)
            if github_use_host_token "${config_file}"; then
                log_warn "Host gh token was rejected by GitHub. Run: gh auth login"
            else
                log_warn "GH_TOKEN was rejected by GitHub (expired or revoked)."
                log_warn "Create a new token and update .aibox-env, or set github.use_host_token: true"
            fi
            ;;
        *) log_warn "Could not verify GitHub token (HTTP ${status})" ;;
    esac
}
