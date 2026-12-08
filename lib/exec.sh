#!/usr/bin/env bash
# exec.sh — Execute a command inside the running VM

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"
# shellcheck source=start.sh
source "${LIB_DIR}/start.sh"

cmd_exec() {
    local config_file="aibox.yaml"

    # Check for --config before the command
    if [[ "${1:-}" == "--config" ]]; then
        config_file="$2"
        shift 2
    fi

    if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
        echo "Usage: aibox exec [--config <path>] <command> [args...]"
        echo ""
        echo "Examples:"
        echo "  aibox exec bash                      # Interactive shell"
        echo "  aibox exec claude 'fix the bug'      # Run Claude Code"
        echo "  aibox exec npm install               # Install packages"
        echo "  aibox exec cat /etc/os-release       # Run any command"
        exit 0
    fi

    if [[ $# -eq 0 ]]; then
        log_error "No command specified."
        echo "Usage: aibox exec <command> [args...]"
        exit 1
    fi

    require_config "${config_file}"

    local config_runtime
    config_runtime=$(parse_config "${config_file}" "runtime" "auto")
    local runtime
    runtime=$(detect_runtime "${config_runtime}") || exit 1

    local project_path
    project_path=$(resolve_project_path "${config_file}") || exit 1
    require_worktree_runtime "${project_path}" "${runtime}"
    local vm_name
    vm_name=$(get_vm_name "${project_path}" "${runtime}")
    require_registered_config "${vm_name}" "${config_file}"
    local workdir
    workdir=$(vm_workdir "${project_path}")

    if ! vm_is_running "${vm_name}" "${runtime}"; then
        log_error "VM '${vm_name}' is not running. Run 'aibox start' first."
        exit 1
    fi

    # Never run the agent in an unprotected VM. Isolation and network rules don't
    # survive a reboot, and OrbStack can start the VM on its own (bypassing aibox start).
    if ! check_fs_isolation "${vm_name}" "${runtime}" || ! check_network_rules "${vm_name}" "${runtime}"; then
        log_warn "VM protections are missing (VM was restarted outside aibox). Re-applying..."
        _secure_vm "${vm_name}" "${runtime}" "${config_file}" "${project_path}" >/dev/null
        log_success "Protections restored."
    fi

    # Mirror the project (or this worktree and its shared .git) at its Mac path, on demand:
    # another worktree may have started the VM, or this one was created since. No restart.
    local mirrors=() m
    while IFS= read -r m; do [[ -n "${m}" ]] && mirrors+=("${m}"); done <<< "$(project_mirrors "${project_path}")"
    if [[ "${runtime}" == orbstack && ${#mirrors[@]} -gt 0 ]] && ! apply_worktree_mounts "${vm_name}" "${mirrors[@]}" >/dev/null; then
        log_error "Could not mount this worktree in the VM. Try: aibox stop && aibox start"
        exit 3
    fi

    # Re-protect host-run files on every exec (cheap, idempotent): covers repos and config
    # files that appeared since the last command. See protect.sh.
    if ! apply_project_protection "${vm_name}" "${runtime}" "${config_file}" "${project_path}" >/dev/null; then
        log_error "Could not protect .git and aibox config inside the VM. Not running the command."
        exit 3
    fi

    # Pre-flight: warn if running Claude Code without an API key
    # OAuth login won't work inside the VM (no browser, no macOS Keychain)
    if [[ "$1" == "claude" ]]; then
        _check_claude_auth "${config_file}" "pre" "${vm_name}" "${runtime}"
    fi

    # Execute command inside VM as the unprivileged "agent" user
    # The agent user has no sudo access — cannot unmount /mnt/mac or escalate privileges
    #
    # Env vars from .aibox-env go to orb via ORBENV (orb run doesn't source
    # /etc/profile.d/ for non-login shells). They are set only in the environment of the
    # orb command (env_pairs), never exported into this host process: the env file is in
    # the project, and a planted PATH= or DYLD_*= must not change what runs on the host.
    local env_file
    env_file=$(config_env_file "${config_file}")
    local orbenv_names=""
    local env_pairs=()
    if [[ -n "${env_file}" && -f "${env_file}" ]]; then
        while IFS= read -r line || [[ -n "${line}" ]]; do
            [[ -z "${line}" || "${line}" == \#* ]] && continue

            # Validate KEY=VALUE format
            if [[ "${line}" != *=* ]]; then
                log_warn "Skipping invalid line in ${env_file}: expected KEY=VALUE"
                continue
            fi

            local key="${line%%=*}"
            local val="${line#*=}"

            # Validate key: a valid name, and not one that changes host behavior
            if ! env_name_allowed "${key}"; then
                log_warn "Skipping variable '${key}' in ${env_file}: invalid or not allowed"
                continue
            fi

            env_pairs+=("${key}=${val}")
            orbenv_names+="${orbenv_names:+:}${key}"
        done < "${env_file}"
    fi

    # Also include pass-through vars
    local passthrough_vars
    passthrough_vars=$(parse_env_passthrough "${config_file}")
    while IFS= read -r var_name; do
        [[ -z "${var_name}" ]] && continue
        if [[ -n "${!var_name:-}" ]]; then
            orbenv_names+="${orbenv_names:+:}${var_name}"
        fi
    done <<< "${passthrough_vars}"

    # Optionally hand the agent the host's current gh token (never written to disk)
    if github_use_host_token "${config_file}"; then
        if [[ "${runtime}" == "orbstack" ]]; then
            local host_token
            host_token=$(github_host_token)
            if [[ -n "${host_token}" ]]; then
                env_pairs+=("GH_TOKEN=${host_token}")
                [[ ":${orbenv_names}:" == *":GH_TOKEN:"* ]] || orbenv_names+="${orbenv_names:+:}GH_TOKEN"
            else
                log_warn "github.use_host_token is on, but gh isn't logged in on the host. Run: gh auth login"
            fi
        else
            log_warn "github.use_host_token is only supported with OrbStack"
        fi
    fi

    local exit_code=0
    case "${runtime}" in
        orbstack)
            # Resolve orb with the host's own PATH, before any project-supplied variables
            local orb_bin
            orb_bin=$(command -v orb)
            env ${env_pairs[@]+"${env_pairs[@]}"} ORBENV="${orbenv_names}" \
                "${orb_bin}" run -m "${vm_name}" -u agent -w "${workdir}" "$@" || exit_code=$?
            ;;
        lima)
            limactl shell --workdir /workspace "${vm_name}" -- sudo -u agent "$@" || exit_code=$?
            ;;
    esac

    # If command failed, check if the VM crashed vs the command itself failing
    # If Claude Code exited, check if it was an auth failure
    if [[ "${exit_code}" -ne 0 && "${1:-}" == "claude" ]]; then
        _check_claude_auth "${config_file}" "post" "${vm_name}" "${runtime}"
    fi
    if [[ "${exit_code}" -ne 0 ]]; then
        if ! vm_is_running "${vm_name}" "${runtime}"; then
            log_error "VM '${vm_name}' stopped unexpectedly during execution."
            log_error "Run 'aibox start' to restart, or 'aibox setup' to recreate."
            exit 3
        fi
        exit "${exit_code}"
    fi
}

_check_claude_auth() {
    local config_file="$1"
    local phase="${2:-pre}"  # "pre" (before exec) or "post" (after failure)
    local vm_name="${3:-}"
    local runtime="${4:-}"

    local has_key=false

    if [[ "${phase}" == "post" ]]; then
        # Post-failure: check what's actually available inside the VM

        # Check the OAuth credentials file inside the VM (without reading the token out)
        if vm_exec "${vm_name}" "${runtime}" sudo -u agent test -s /home/agent/.claude/.credentials.json 2>/dev/null; then
            has_key=true
        fi

        # Check ANTHROPIC_API_KEY in the VM environment
        if [[ "${has_key}" == "false" ]]; then
            local vm_key
            vm_key=$(vm_exec "${vm_name}" "${runtime}" sudo -u agent bash -lc 'echo $ANTHROPIC_API_KEY' 2>/dev/null) || true
            if [[ -n "${vm_key}" ]]; then
                has_key=true
            fi
        fi
    else
        # Pre-flight: check host-side config to predict availability

        # Check 1: OAuth credentials synced into the VM by aibox start
        if vm_exec "${vm_name}" "${runtime}" sudo test -s /home/agent/.claude/.credentials.json 2>/dev/null; then
            has_key=true
        fi

        # Check 2: ANTHROPIC_API_KEY in host environment (will be passed through)
        if [[ "${has_key}" == "false" ]]; then
            local passthrough_vars
            passthrough_vars=$(parse_env_passthrough "${config_file}")
            if echo "${passthrough_vars}" | grep -qx "ANTHROPIC_API_KEY" && [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
                has_key=true
            fi
        fi

        # Check 3: ANTHROPIC_API_KEY in .aibox-env file
        if [[ "${has_key}" == "false" ]]; then
            local env_file
            env_file=$(config_env_file "${config_file}")
            if [[ -n "${env_file}" && -f "${env_file}" ]] && grep -q "^ANTHROPIC_API_KEY=" "${env_file}" 2>/dev/null; then
                has_key=true
            fi
        fi

        # Check 4: ANTHROPIC_API_KEY in static env vars
        if [[ "${has_key}" == "false" ]]; then
            local static_vars
            static_vars=$(parse_env_static "${config_file}")
            if echo "${static_vars}" | grep -q "^ANTHROPIC_API_KEY="; then
                has_key=true
            fi
        fi
    fi

    if [[ "${has_key}" == "false" ]]; then
        if [[ "${phase}" == "pre" ]]; then
            log_warn "No Claude credentials found. OAuth login will not work inside the VM"
            log_warn "(the VM cannot open a browser or access the macOS Keychain)."
            echo ""
            echo "  To fix:"
            echo ""
            echo "    1. Run 'claude login' on the host, then 'aibox start' (syncs OAuth)"
            echo "    2. Or set ANTHROPIC_API_KEY in .aibox-env or your shell environment"
            echo ""
        else
            log_error "Claude Code failed — this may be an authentication issue."
            echo ""
            echo "  Run 'claude login' on the host, then 'aibox start' to sync credentials."
            echo "  Or set ANTHROPIC_API_KEY in .aibox-env and restart."
            echo ""
        fi
    fi
}
