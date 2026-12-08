#!/usr/bin/env bash
# start.sh — Start an existing VM and apply rules

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"
# shellcheck source=network.sh
source "${LIB_DIR}/network.sh"
# shellcheck source=github.sh
source "${LIB_DIR}/github.sh"
# shellcheck source=protect.sh
source "${LIB_DIR}/protect.sh"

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
    project_path=$(resolve_project_path "${config_file}") || exit 1
    require_worktree_runtime "${project_path}" "${runtime}"
    local vm_name
    vm_name=$(get_vm_name "${project_path}" "${runtime}")

    # Check VM exists
    if ! vm_exists "${vm_name}" "${runtime}"; then
        log_error "VM '${vm_name}' not found. Run 'aibox setup' first."
        exit 1
    fi
    require_registered_config "${vm_name}" "${config_file}" 1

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
    _sync_claude_credentials "${vm_name}" "${runtime}" "${project_path}"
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

    warn_if_aibox_in_project "${project_path}"

    if [[ "${runtime}" == "orbstack" ]]; then
        local history_src
        if [[ "$(parse_config "${config_file}" "claude.share_history" "false")" == "true" ]]; then
            history_src="${HOME}/.claude/projects"
        else
            prepare_history_dir "${vm_name}"
            history_src="${AIBOX_HISTORY_DIR}"
        fi
        local rc=0
        apply_fs_isolation "${vm_name}" "${project_path}" "${history_src}" >/dev/null 2>&1 || rc=$?
        if [[ "${rc}" -eq 42 ]]; then
            # Host is already hidden, so the history folder or the host handle (for
            # worktrees) can't be attached in place. Happens once when upgrading a VM.
            log_warn "Restarting the VM once to finish upgrading its mounts (sessions running in it will end)..."
            { orb stop "${vm_name}" && orb start "${vm_name}"; } >/dev/null 2>&1 &&
                vm_health_check "${vm_name}" "${runtime}" || {
                log_error "VM restart failed. Run: aibox stop && aibox start"
                exit 3
            }
            apply_fs_isolation "${vm_name}" "${project_path}" "${history_src}" >/dev/null 2>&1 || true
        fi
        if ! check_fs_isolation "${vm_name}" "${runtime}"; then
            log_error "Filesystem isolation failed: the agent can still read host files."
            log_error "Try: aibox teardown && aibox setup"
            exit 3
        fi
        log_check "Filesystem isolated" "host files hidden"

        local mirrors=() m
        while IFS= read -r m; do [[ -n "${m}" ]] && mirrors+=("${m}"); done <<< "$(project_mirrors "${project_path}")"
        if [[ ${#mirrors[@]} -gt 0 ]]; then
            if ! apply_worktree_mounts "${vm_name}" "${mirrors[@]}" >/dev/null; then
                log_error "Could not mount this worktree and its repo's .git in the VM."
                exit 3
            fi
            log_check "Project mirrored" "at its Mac path, so git worktrees resolve"
        fi
    fi

    local protected
    if ! protected=$(apply_project_protection "${vm_name}" "${runtime}" "${config_file}" "${project_path}"); then
        log_error "Could not make .git and aibox config read-only inside the VM."
        log_error "The agent could plant code that runs on your Mac. Try: aibox teardown && aibox setup"
        exit 3
    fi
    local repos="${protected#repos=}"; repos="${repos%% *}"
    log_check "Host-run files protected" "${repos} git repo(s), aibox config read-only in the VM"

    local lockdown_out
    if ! lockdown_out=$(apply_boot_lockdown "${vm_name}" "${runtime}"); then
        printf '%s\n' "${lockdown_out}" >&2
        log_error "Could not install the boot lockdown (no agent jobs and a closed network at VM boot)."
        exit 3
    fi

    # New hosts in the project's .mcp.json need your OK before they join the allowlist
    if mcp_allow_enabled "${config_file}"; then
        mcp_review_project_hosts "${vm_name}" "${project_path}" "${AIBOX_MCP_SEED:-0}"
    fi

    apply_network_rules "${vm_name}" "${runtime}" "${config_file}" >/dev/null
    if ! check_network_rules "${vm_name}" "${runtime}"; then
        log_error "Network rules are not in place."
        exit 3
    fi
    log_check "Network locked to allowlist"

    if mcp_allow_enabled "${config_file}"; then
        local mcp_hosts
        mcp_hosts=$(mcp_allowed_hosts "${vm_name}" "${project_path}" | sed 's/:443$//' | paste -sd, - | sed 's/,/, /g')
        if [[ -n "${mcp_hosts}" ]]; then
            log_check "MCP servers allowed" "${mcp_hosts}"
        fi
    fi
}

# Single-quote a value for a shell script. Values are data: a `$(…)` or a space in
# .aibox-env must not run or split when /etc/profile.d/aibox-env.sh is sourced.
_sh_quote() {
    local v="$1" q="'\\''"
    printf "'%s'" "${v//\'/${q}}"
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
        if ! [[ "${var_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            log_warn "Skipping env.pass_through entry with an invalid name"
            continue
        fi
        if [[ -n "${var_value}" ]]; then
            env_script+="export ${var_name}=$(_sh_quote "${var_value}")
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
        if ! [[ "${kv%%=*}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            log_warn "Skipping env.static entry with an invalid name"
            continue
        fi
        env_script+="export ${kv%%=*}=$(_sh_quote "${kv#*=}")
"
        names+=("${kv%%=*}")
    done <<< "${static_vars}"

    # Load from .aibox-env file
    local env_file
    env_file=$(config_env_file "${config_file}")
    if [[ -n "${env_file}" && -f "${env_file}" ]]; then
        local env_file_vars
        env_file_vars=$(load_env_file "${env_file}")
        while IFS= read -r kv; do
            [[ -z "${kv}" ]] && continue
            local key="${kv%%=*}"
            if [[ "${kv}" != *=* ]] || ! env_name_allowed "${key}"; then
                log_warn "Skipping variable '${key}' in ${env_file}: invalid or not allowed"
                continue
            fi
            # With use_host_token, the host token is injected at exec time instead
            if [[ "${key}" == "GH_TOKEN" || "${key}" == "GITHUB_TOKEN" ]] && github_use_host_token "${config_file}"; then
                continue
            fi
            env_script+="export ${key}=$(_sh_quote "${kv#*=}")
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

# Persistent conversation history for a VM, on the host but outside ~/.claude, so Claude
# on the host never reads what the agent writes there. Sets AIBOX_HISTORY_DIR.
# Created on first use and seeded with the host's existing history for /workspace paths
# (from before history moved here: the VM's cwd is /workspace/…, so its sessions are in
# ~/.claude/projects/-workspace*). Survives aibox teardown.
prepare_history_dir() {
    local vm_name="$1"
    AIBOX_HISTORY_DIR="${AIBOX_DATA_DIR:-${HOME}/.aibox-data}/history/${vm_name}"
    [[ -d "${AIBOX_HISTORY_DIR}" ]] && return 0

    mkdir -p "${AIBOX_HISTORY_DIR}" && chmod 700 "${AIBOX_HISTORY_DIR}"
    local d copied=0
    for d in "${HOME}"/.claude/projects/-workspace*; do
        [[ -d "${d}" ]] || continue
        cp -Rp "${d}" "${AIBOX_HISTORY_DIR}/" && copied=$((copied + 1))
    done
    if [[ "${copied}" -gt 0 ]]; then
        local shown="${AIBOX_HISTORY_DIR}"
        # shellcheck disable=SC2088  # a literal ~ for display
        [[ "${shown}" == "${HOME}"/* ]] && shown="~/${shown#"${HOME}"/}"
        log_check "History copied" "${copied} project(s) → ${shown}"
    fi
}

# Files and directories in ~/.claude that are runtime data, not configuration. They are
# not copied into the VM. history.jsonl (every prompt typed on the Mac, in any project),
# sessions and backups (old copies of ~/.claude.json) say a lot about work outside this
# project, so they stay on the Mac.
AIBOX_CLAUDE_SYNC_EXCLUDES=(projects .credentials.json file-history shell-snapshots todos
    debug statsig telemetry ide session-env paste-cache
    history.jsonl sessions backups cache downloads stats-cache.json
    mcp-needs-auth-cache.json .last-cleanup .last-update-result.json .DS_Store)

# Earlier aibox versions copied these from the host. They are removed from the VM once.
AIBOX_CLAUDE_SYNC_PURGE=(history.jsonl sessions backups cache downloads stats-cache.json
    mcp-needs-auth-cache.json)

# Copy the host's ~/.claude configuration (settings, plugins, commands, agents, skills,
# CLAUDE.md …) into the VM's own ~/.claude. One-way: changes the agent makes there stay in
# the VM and are overwritten on the next start; they never reach the host. See
# apply_fs_isolation for why ~/.claude is not shared.
#
# The archive is unpacked as the agent user, not root: ~/.claude belongs to the agent, and
# root following a symlink planted there would write outside it.
sync_claude_config() {
    local vm_name="$1" runtime="$2"
    local claude_dir="${HOME}/.claude"
    [[ -d "${claude_dir}" ]] || return 0

    # Anchor each exclude to the top of ~/.claude: a bare ./cache also matches
    # ./plugins/cache (where installed plugins live). bsdtar (macOS) anchors with ^,
    # GNU tar with --anchored.
    local excludes=(--exclude "._*") x anchor="^"
    if ! tar --version 2>/dev/null | grep -q bsdtar; then
        anchor=""
        excludes+=(--anchored)
    fi
    for x in "${AIBOX_CLAUDE_SYNC_EXCLUDES[@]}"; do
        excludes+=(--exclude "${anchor}./${x}")
    done
    # tar exits 1 when a file changes while it is read (Claude running on the Mac). The
    # copy is still good, so only the VM side decides success.
    { COPYFILE_DISABLE=1 tar -C "${claude_dir}" "${excludes[@]}" -cf - . 2>/dev/null || true; } |
        vm_exec "${vm_name}" "${runtime}" sudo bash -c "
            set -e
            if [ -L /home/agent/.claude ]; then rm -f /home/agent/.claude; fi
            install -d -o agent -g agent -m 700 /home/agent/.claude
            install -d -m 700 /var/lib/aibox
            if [ ! -e /var/lib/aibox/claude-sync-v2 ]; then
                cd /home/agent/.claude
                rm -rf -- ${AIBOX_CLAUDE_SYNC_PURGE[*]}
                find . -maxdepth 1 -name '._*' -delete
                cd /
                touch /var/lib/aibox/claude-sync-v2
            fi
            sudo -u agent tar -C /home/agent/.claude -xf -
        " 2>/dev/null
}

# Write stdin to a file in the agent's home, as the agent user (mode 600). Root never
# opens the path: if the agent swapped it for a symlink, root would overwrite the target
# and hand its ownership to the agent (/etc/passwd, say), which is root in the VM and,
# on OrbStack, your Mac's files. Arg 3 is relative to /home/agent.
_write_agent_file() {
    local vm_name="$1" runtime="$2" rel="$3"
    # shellcheck disable=SC2016  # expanded in the VM
    vm_exec "${vm_name}" "${runtime}" sudo -u agent -H bash -c '
        set -e
        umask 077
        cd "$HOME"
        mkdir -p "$(dirname "$1")"
        rm -f "$1"
        cat > "$1"
    ' aibox-write "${rel}" 2>/dev/null
}

# Write the Claude OAuth credentials JSON (arg 3) to the VM's ~/.claude, readable only by
# agent. It goes over stdin and lives only on the VM's disk.
_write_vm_claude_credentials() {
    local vm_name="$1" runtime="$2" creds="$3"
    printf '%s' "${creds}" | _write_agent_file "${vm_name}" "${runtime}" .claude/.credentials.json
}

# ~/.claude.json for the VM: the host's file with installMethod set to npm (that is how
# Claude Code is installed there) and "projects" cut down to this project. The other
# entries describe everything else you work on, which the agent has no need to see.
_vm_claude_state() {
    local state_file="$1"; shift
    if command -v osascript &>/dev/null; then
        osascript -l JavaScript - "${state_file}" "$@" 2>/dev/null <<'JXA' && return 0
ObjC.import('Foundation');
function run(argv) {
    const file = argv[0], keep = argv.slice(1);
    const s = $.NSString.stringWithContentsOfFileEncodingError(file, $.NSUTF8StringEncoding, null);
    if (s.isNil()) throw new Error('unreadable');
    const d = JSON.parse(s.js);
    d.installMethod = 'npm';
    const projects = {};
    Object.keys(d.projects || {}).forEach(k => {
        if (k === '/workspace' || k.indexOf('/workspace/') === 0 ||
            keep.some(p => k === p || k.indexOf(p + '/') === 0)) projects[k] = d.projects[k];
    });
    d.projects = projects;
    return JSON.stringify(d, null, 2);
}
JXA
    fi
    # No JSON parser (not macOS) or the file didn't parse: copy nothing rather than all of it
    return 1
}

_sync_claude_credentials() {
    local vm_name="$1"
    local runtime="$2"
    local project_path="${3:-}"

    local keychain_service="Claude Code-credentials"
    local keychain_account
    keychain_account="$(whoami)"

    # Extract OAuth credentials from macOS Keychain
    local creds
    creds=$(security find-generic-password -s "${keychain_service}" -a "${keychain_account}" -w 2>/dev/null) || true

    if sync_claude_config "${vm_name}" "${runtime}"; then
        log_check "Claude config copied" "settings, plugins, commands (VM-local copy)"
    else
        log_warn "Could not copy ~/.claude configuration into the VM"
    fi

    # The token goes into the VM over stdin and lives only on the VM's own disk. It is
    # never written to the host as a plaintext file.
    if [[ -n "${creds}" ]]; then
        if _write_vm_claude_credentials "${vm_name}" "${runtime}" "${creds}"; then
            AIBOX_CLAUDE_SYNCED=1
            log_check "Claude login synced" "from Keychain"
        else
            log_warn "Failed to copy Claude credentials into the VM"
        fi
    else
        log_warn "No Claude Code credentials found in Keychain. Run 'claude login' on the host first."
    fi

    # Older aibox versions wrote the token to the host as ~/.claude/.credentials.json
    # (mode 644). macOS Claude Code uses the Keychain, so that copy isn't needed.
    local old_creds="${HOME}/.claude/.credentials.json"
    if [[ -f "${old_creds}" ]] && grep -q '"accessToken"' "${old_creds}" 2>/dev/null; then
        chmod 600 "${old_creds}" 2>/dev/null || true
        log_warn "${old_creds} holds a plaintext copy of your Claude token (left by an older aibox)."
        log_warn "aibox no longer uses it. Delete it unless something else needs it: rm ${old_creds}"
    fi

    # Host paths stored in Claude Code config (/Users/<user>/.claude/...) are made to
    # resolve inside the VM by apply_fs_isolation (see common.sh).

    # Copy ~/.claude.json into the VM so Claude Code skips onboarding.
    # This file lives outside ~/.claude/, so sync_claude_config doesn't cover it.
    local state_file="${HOME}/.claude.json"
    if [[ -f "${state_file}" ]]; then
        local keep=() patched
        if [[ -n "${project_path}" ]]; then
            keep+=("${project_path}" "$(repo_main_path "${project_path}")")
        fi
        if patched=$(_vm_claude_state "${state_file}" ${keep[@]+"${keep[@]}"}); then
            printf '%s' "${patched}" | _write_agent_file "${vm_name}" "${runtime}" .claude.json ||
                log_warn "Could not copy ~/.claude.json into the VM"
        else
            log_warn "Could not read ~/.claude.json; Claude Code in the VM may ask to be set up again"
        fi
    fi
}
