#!/usr/bin/env bash
# config.sh — Parse and validate aibox.yaml configuration

# Parse a YAML value (simple key: value pairs, no nesting beyond one level)
# Uses grep/sed for portability — no python/ruby dependency
# For nested keys, use dot notation: parse_config "resources.cpu"
parse_config() {
    local config_file="$1"
    local key="$2"
    local default="${3:-}"

    if [[ ! -f "${config_file}" ]]; then
        echo "${default}"
        return
    fi

    local value=""

    # Handle dot notation for nested keys (e.g., resources.cpu, provision.languages.node)
    if [[ "${key}" == *.* ]]; then
        # Count depth
        local depth
        depth=$(echo "${key}" | tr -cd '.' | wc -c | tr -d ' ')

        if [[ "${depth}" -eq 1 ]]; then
            # Two levels: parent.child (e.g., resources.cpu)
            local parent="${key%%.*}"
            local child="${key#*.}"

            value=$(awk -v parent="${parent}" -v child="${child}" '
                /^[a-z]/ { section = $0; sub(/:.*/, "", section) }
                section == parent && $0 ~ "^  " child ":" {
                    val = $0
                    sub(/^[[:space:]]*[^:]+:[[:space:]]*/, "", val)
                    sub(/[[:space:]]*#.*$/, "", val)
                    gsub(/^["'"'"']|["'"'"']$/, "", val)
                    print val
                    exit
                }
            ' "${config_file}")
        elif [[ "${depth}" -eq 2 ]]; then
            # Three levels: grandparent.parent.child (e.g., provision.languages.node)
            local gp="${key%%.*}"
            local rest="${key#*.}"
            local par="${rest%%.*}"
            local child="${rest#*.}"

            value=$(awk -v gp="${gp}" -v par="${par}" -v child="${child}" '
                /^[a-z]/ { section = $0; sub(/:.*/, "", section); subsection = "" }
                section == gp && /^  [a-z]/ { sub(/^  /, ""); sub(/:.*/, ""); subsection = $0 }
                section == gp && subsection == par && $0 ~ "^    " child ":" {
                    val = $0
                    sub(/^[[:space:]]*[^:]+:[[:space:]]*/, "", val)
                    sub(/[[:space:]]*#.*$/, "", val)
                    gsub(/^["'"'"']|["'"'"']$/, "", val)
                    print val
                    exit
                }
            ' "${config_file}")
        fi
    else
        # Top-level key
        value=$(awk -v key="${key}" '
            /^[a-z]/ && $0 ~ "^" key ":" {
                val = $0
                sub(/^[^:]+:[[:space:]]*/, "", val)
                sub(/[[:space:]]*#.*$/, "", val)
                gsub(/^["'"'"']|["'"'"']$/, "", val)
                print val
                exit
            }
        ' "${config_file}")
    fi

    echo "${value:-${default}}"
}

# Parse a YAML list (returns newline-separated values)
parse_config_list() {
    local config_file="$1"
    local section="$2"
    local subsection="${3:-}"

    if [[ ! -f "${config_file}" ]]; then
        return
    fi

    if [[ -n "${subsection}" ]]; then
        # Nested list: section.subsection
        awk -v section="${section}" -v subsection="${subsection}" '
            /^[a-z]/ { current_section = $0; sub(/:.*/, "", current_section); in_sub = 0 }
            current_section == section && $0 ~ "^  " subsection ":" { in_sub = 1; next }
            current_section == section && in_sub && /^    - / {
                val = $0
                sub(/^[[:space:]]*- [[:space:]]*/, "", val)
                sub(/[[:space:]]*#.*$/, "", val)
                gsub(/^["'"'"']|["'"'"']$/, "", val)
                print val
            }
            current_section == section && in_sub && /^  [a-z]/ { in_sub = 0 }
            /^[a-z]/ && current_section != section { in_sub = 0 }
        ' "${config_file}"
    else
        # Top-level list
        awk -v section="${section}" '
            /^[a-z]/ { current_section = $0; sub(/:.*/, "", current_section) }
            current_section == section && /^  - / {
                val = $0
                sub(/^[[:space:]]*- [[:space:]]*/, "", val)
                sub(/[[:space:]]*#.*$/, "", val)
                gsub(/^["'"'"']|["'"'"']$/, "", val)
                print val
            }
        ' "${config_file}"
    fi
}

# Parse network allow rules (returns host:port pairs)
parse_network_rules() {
    local config_file="$1"

    if [[ ! -f "${config_file}" ]]; then
        return
    fi

    awk '
        /^network:/ { in_network = 1; next }
        /^[a-z]/ && !/^network:/ { in_network = 0 }
        /^[[:space:]]*#/ { next }
        in_network && /^  allow:/ { in_allow = 1; next }
        in_network && /^  [a-z]/ && !/^  allow:/ { in_allow = 0 }
        in_allow && /host:/ {
            host = $0
            sub(/.*host:[[:space:]]*/, "", host)
            sub(/[[:space:]]*#.*$/, "", host)
            gsub(/["'"'"']/, "", host)
        }
        in_allow && /port:/ {
            port = $0
            sub(/.*port:[[:space:]]*/, "", port)
            sub(/[[:space:]]*#.*$/, "", port)
            if (host != "" && port != "") {
                print host ":" port
            }
        }
    ' "${config_file}"
}

# Parse host_services (returns port numbers)
parse_host_services() {
    local config_file="$1"

    if [[ ! -f "${config_file}" ]]; then
        return
    fi

    awk '
        /^network:/ { in_network = 1; next }
        /^[a-z]/ && !/^network:/ { in_network = 0 }
        /^[[:space:]]*#/ { next }
        in_network && /^  host_services:/ { in_hs = 1; next }
        in_network && /^  [a-z]/ { in_hs = 0 }
        in_hs && /port:/ {
            port = $0
            sub(/.*port:[[:space:]]*/, "", port)
            sub(/[[:space:]]*#.*$/, "", port)
            print port
        }
    ' "${config_file}"
}

# Parse environment pass_through list
parse_env_passthrough() {
    local config_file="$1"
    parse_config_list "${config_file}" "env" "pass_through"
}

# Parse static env vars (returns KEY=VALUE pairs)
parse_env_static() {
    local config_file="$1"

    if [[ ! -f "${config_file}" ]]; then
        return
    fi

    awk '
        /^env:/ { in_env = 1; next }
        /^[a-z]/ && !/^env:/ { in_env = 0 }
        in_env && /^  static:/ { in_static = 1; next }
        in_env && /^  [a-z]/ && !/^  static:/ { in_static = 0 }
        in_static && /^    [A-Z]/ {
            line = $0
            sub(/^[[:space:]]*/, "", line)
            sub(/[[:space:]]*#.*$/, "", line)
            # Convert "KEY: value" to "KEY=value"
            sub(/:[[:space:]]*/, "=", line)
            gsub(/["'"'"']/, "", line)
            print line
        }
    ' "${config_file}"
}

# Load env vars from .aibox-env file
load_env_file() {
    local env_file="$1"

    if [[ ! -f "${env_file}" ]]; then
        return
    fi

    while IFS= read -r line || [[ -n "${line}" ]]; do
        # Skip comments and empty lines
        [[ -z "${line}" || "${line}" == \#* ]] && continue
        echo "${line}"
    done < "${env_file}"
}

# Validate config file
validate_config() {
    local config_file="$1"
    local errors=0

    if [[ ! -f "${config_file}" ]]; then
        log_error "Config file not found: ${config_file}"
        return 1
    fi

    # Validate runtime
    local runtime
    runtime=$(parse_config "${config_file}" "runtime" "auto")
    if [[ "${runtime}" != "auto" && "${runtime}" != "orbstack" && "${runtime}" != "lima" ]]; then
        log_error "Invalid runtime: ${runtime}. Must be 'orbstack', 'lima', or omit for auto."
        ((errors++))
    fi

    # Validate resource limits
    local cpu memory disk
    cpu=$(parse_config "${config_file}" "resources.cpu" "4")
    memory=$(parse_config "${config_file}" "resources.memory" "4096")
    disk=$(parse_config "${config_file}" "resources.disk" "20")

    # Digits only before comparing: [[ -lt ]] evaluates its operands as arithmetic, which
    # lets a value like a[$(cmd)] run a command, and makes words compare as 0.
    if [[ ! "${cpu}" =~ ^[0-9]{1,6}$ ]] || [[ "${cpu}" -lt 1 || "${cpu}" -gt 8 ]]; then
        log_error "Invalid CPU count: ${cpu}. Must be 1-8."
        ((errors++))
    fi

    if [[ ! "${memory}" =~ ^[0-9]{1,6}$ ]] || [[ "${memory}" -lt 512 || "${memory}" -gt 16384 ]]; then
        log_error "Invalid memory: ${memory}MB. Must be 512-16384."
        ((errors++))
    fi

    if [[ ! "${disk}" =~ ^[0-9]{1,6}$ ]] || [[ "${disk}" -lt 5 || "${disk}" -gt 100 ]]; then
        log_error "Invalid disk: ${disk}GB. Must be 5-100."
        ((errors++))
    fi

    # Validate project path
    local project_path
    project_path=$(parse_config "${config_file}" "project_path" ".")
    if ! (cd "$(dirname "${config_file}")" && [[ -d "${project_path}" ]]); then
        log_error "Project path not found: ${project_path}"
        ((errors++))
    fi

    return "${errors}"
}

# The project directory is writable by the agent, so paths in aibox.yaml and the files
# they point to are untrusted input for aibox on the host. A planted symlink, or an
# env_file/post_install outside the project, would make aibox read any host file (such
# as ~/.ssh/id_rsa) and copy its contents into the VM.
#
# Returns 0 if path (relative to the current directory) is safe to read: it doesn't exist
# yet, or it is a regular file, not a symlink, inside the config file's directory.
config_path_safe() {
    local config_file="$1" path="$2"
    [[ -e "${path}" || -L "${path}" ]] || return 0
    if [[ -L "${path}" ]]; then
        log_warn "Ignoring ${path}: it is a symlink"
        return 1
    fi
    local base dir
    base=$(cd -P "$(dirname "${config_file}")" 2>/dev/null && pwd) || return 1
    dir=$(cd -P "$(dirname "${path}")" 2>/dev/null && pwd) || return 1
    case "${dir}/" in
        "${base}/"*) return 0 ;;
    esac
    log_warn "Ignoring ${path}: it is outside the project directory (${base})"
    return 1
}

# Path of the env file (env_file, default .aibox-env), or nothing if it isn't safe to read.
config_env_file() {
    local config_file="$1"
    local env_file
    env_file=$(parse_config "${config_file}" "env_file" ".aibox-env")
    env_file=$(_config_relative "${config_file}" "${env_file}")
    config_path_safe "${config_file}" "${env_file}" || return 0
    echo "${env_file}"
}

# Path of the post_install script, or nothing if unset or not safe to read.
config_post_install() {
    local config_file="$1" script
    script=$(parse_config "${config_file}" "provision.post_install" "")
    [[ -n "${script}" ]] || return 0
    script=$(_config_relative "${config_file}" "${script}")
    config_path_safe "${config_file}" "${script}" 2>/dev/null || return 0
    echo "${script}"
}

# A path from the config, relative to the config file's directory (so --config works from
# another directory). Unchanged when the config is in the current directory.
_config_relative() {
    local config_file="$1" path="$2" dir
    dir=$(dirname "${config_file}")
    if [[ "${path}" == /* || "${dir}" == . ]]; then
        echo "${path}"
    else
        echo "${dir}/${path}"
    fi
}

# Whether an env file may set this variable. Valid names only, and none that change how
# the shell or aibox itself behave on the host (or that would break the VM).
env_name_allowed() {
    local key="$1"
    [[ "${key}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
    case "${key}" in
        PATH|HOME|USER|LOGNAME|SHELL|IFS|ENV|BASH_ENV|SHELLOPTS|BASHOPTS|PS4|PROMPT_COMMAND|CDPATH|GLOBIGNORE|TMPDIR|ORBENV)
            return 1 ;;
        LD_*|DYLD_*|BASH_FUNC_*|ORB_*)
            return 1 ;;
    esac
    return 0
}

# aibox trust-config: record the config file found here as the one this VM uses. Needed
# after you move or add an aibox.yaml yourself (see require_registered_config). It asks
# first, showing the file, because the agent may be the one who put it there.
cmd_trust_config() {
    local config_file="aibox.yaml" skip_confirm=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --config) config_file="$2"; shift 2 ;;
            --yes|-y) skip_confirm=true; shift ;;
            --help|-h) echo "Usage: aibox trust-config [--yes] [--config <path>]"; exit 0 ;;
            *) log_error "Unknown option: $1"; exit 1 ;;
        esac
    done
    require_config "${config_file}"

    local runtime project_path vm_name
    runtime=$(detect_runtime "$(parse_config "${config_file}" "runtime" "auto")") || exit 1
    project_path=$(resolve_project_path "${config_file}") || exit 1
    vm_name=$(get_vm_name "${project_path}" "${runtime}")

    echo ""
    log_info "VM:      ${vm_name}"
    log_info "Config:  $(config_abs_path "${config_file}")"
    log_info "Project: ${project_path}"
    echo ""
    if [[ "${skip_confirm}" != true ]]; then
        log_warn "Only continue if you wrote this file. Read it first: it decides what the agent gets"
        log_warn "(GitHub token, host environment variables, network access)."
        local confirm
        read -rp "Use this config for '${vm_name}'? [y/N] " confirm || confirm=""
        if [[ "${confirm}" != [yY] && "${confirm}" != [yY][eE][sS] ]]; then
            log_info "Cancelled."
            exit 2
        fi
    fi
    register_config "${vm_name}" "${config_file}" 1
    log_success "Config registered for '${vm_name}'."
}
