#!/usr/bin/env bash
# setup.sh — Create and provision a new VM

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"
# shellcheck source=start.sh
source "${LIB_DIR}/start.sh"

cmd_setup() {
    local config_file="aibox.yaml"
    local runtime_pref="auto"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --config) config_file="$2"; shift 2 ;;
            --runtime) runtime_pref="$2"; shift 2 ;;
            --help|-h)
                echo "Usage: aibox setup [--config <path>] [--runtime <orbstack|lima>]"
                exit 0
                ;;
            *) log_error "Unknown option: $1"; exit 1 ;;
        esac
    done

    require_config "${config_file}"

    # Validate config
    if ! validate_config "${config_file}"; then
        log_error "Fix config errors before setup."
        exit 1
    fi

    local start_time
    start_time=$(date +%s)

    # Detect runtime
    local config_runtime
    config_runtime=$(parse_config "${config_file}" "runtime" "auto")
    [[ "${runtime_pref}" != "auto" ]] && config_runtime="${runtime_pref}"

    local runtime
    runtime=$(detect_runtime "${config_runtime}") || exit 2

    # Get VM name
    local project_path
    project_path=$(resolve_project_path "${config_file}") || exit 1
    require_worktree_runtime "${project_path}" "${runtime}"
    local vm_name
    vm_name=$(get_vm_name "${project_path}" "${runtime}")
    # In a worktree, the VM belongs to the main checkout: /workspace is the main checkout
    # and the worktree is mirror-mounted at its own path (see worktree_info)
    local repo_path
    repo_path=$(repo_main_path "${project_path}")

    # Check if already exists
    if vm_exists "${vm_name}" "${runtime}"; then
        log_warn "VM '${vm_name}' already exists."
        log_warn "Run 'aibox teardown' first, or 'aibox start' to use existing VM."
        exit 1
    fi

    log_info "Setting up VM '${vm_name}'..."
    log_step "Runtime: ${runtime}"
    log_step "Project: ${repo_path} → /workspace"
    [[ "${repo_path}" != "${project_path}" ]] && log_step "Worktree: ${project_path} → $(vm_workdir "${project_path}")"

    # Read resource limits
    local cpu memory disk
    cpu=$(parse_config "${config_file}" "resources.cpu" "4")
    memory=$(parse_config "${config_file}" "resources.memory" "4096")
    disk=$(parse_config "${config_file}" "resources.disk" "20")

    log_step "Resources: ${cpu} CPU, ${memory}MB RAM, ${disk}GB disk"

    # Create VM
    case "${runtime}" in
        orbstack)
            _setup_orbstack "${vm_name}" "${repo_path}" "${cpu}" "${memory}" "${disk}"
            ;;
        lima)
            _setup_lima "${vm_name}" "${project_path}" "${cpu}" "${memory}" "${disk}" "${config_file}"
            ;;
    esac

    # From here on, this VM only accepts this config file (see require_registered_config)
    register_config "${vm_name}" "${config_file}"
    rm -f "$(mcp_approved_file "${vm_name}")"

    # Run provisioning
    log_info "Provisioning VM..."
    _provision_vm "${vm_name}" "${runtime}" "${config_file}"

    # Apply + verify filesystem isolation and network rules
    # .mcp.json hosts present now are taken as yours: no agent has run in this VM yet
    AIBOX_MCP_SEED=1 _secure_vm "${vm_name}" "${runtime}" "${config_file}" "${project_path}"

    _sync_claude_credentials "${vm_name}" "${runtime}" "${project_path}"
    _inject_env_vars "${vm_name}" "${runtime}" "${config_file}"
    check_github_token "${config_file}"

    local end_time elapsed
    end_time=$(date +%s)
    elapsed=$((end_time - start_time))

    log_success "VM ready (setup took $(format_duration ${elapsed}))"
}

_setup_orbstack() {
    local vm_name="$1" project_path="$2" cpu="$3" memory="$4" disk="$5"

    # Create Ubuntu VM with OrbStack
    # Note: OrbStack manages resources at the engine level, not per-machine.
    # CPU/memory limits are advisory — OrbStack shares host resources efficiently.
    orb create ubuntu "${vm_name}" 2>&1 || {
        log_error "Failed to create OrbStack VM"
        exit 3
    }

    # Set up workspace with filesystem isolation (defense in depth)
    #
    # SECURITY MODEL:
    # OrbStack auto-mounts the ENTIRE host filesystem at /mnt/mac. An AI agent
    # with sudo could unmount any overlay. OrbStack's shared kernel architecture
    # means there's no way to fully prevent this at the VM level.
    #
    # Our approach (sufficient for AI agent isolation, not for adversarial threats):
    # 1. Create a non-root "agent" user with NO sudo access
    # 2. Bind-mount only the project dir to /workspace
    # 3. Mount tmpfs over /mnt/mac (non-root can't unmount)
    # 4. aibox exec runs commands as "agent" user
    #
    # For stronger isolation, use Lima runtime (--runtime lima) which only mounts
    # the project directory — no host filesystem access at all.

    log_step "Configuring filesystem isolation..."
    orb run -m "${vm_name}" sudo bash -c "
        set -e
        # Create the agent user — no sudo, no password
        useradd -m -s /bin/bash -G video agent 2>/dev/null || true
        deluser agent sudo 2>/dev/null || true
        deluser agent admin 2>/dev/null || true

        # Persist the project bind mount across reboots. (The tmpfs overlays that hide
        # the host can't be persisted: OrbStack re-mounts the host after fstab runs, so
        # aibox re-applies them on every start/exec — see apply_fs_isolation.)
        # ~/.claude is VM-local on purpose: it is not bind-mounted from the host.
        grep -qF ' /workspace ' /etc/fstab || echo '/mnt/mac${project_path} /workspace none bind 0 0' >> /etc/fstab

        mkdir -p /workspace /home/agent/.config /home/agent/.claude
        chmod 700 /home/agent/.claude
        chown -R agent:agent /home/agent
    " 2>&1 || {
        log_error "Failed to create agent user"
        exit 3
    }

    # Isolation itself (hiding the host, binding /workspace and the history folder) is
    # applied by _secure_vm right after provisioning. The agent user runs nothing before
    # then, and doing it here would hide the host before the history folder is attached.
    orb run -m "${vm_name}" sudo chown agent:agent /workspace 2>/dev/null || true
}

_setup_lima() {
    local vm_name="$1" project_path="$2" cpu="$3" memory="$4" disk="$5" config_file="$6"

    # Generate Lima YAML config
    local lima_dir lima_config
    lima_dir=$(mktemp -d "${TMPDIR:-/tmp}/aibox-lima.XXXXXX")
    lima_config="${lima_dir}/${vm_name}.yaml"
    cat > "${lima_config}" <<YAML
# Generated by aibox
arch: aarch64
images:
  - location: "https://cloud-images.ubuntu.com/releases/22.04/release/ubuntu-22.04-server-cloudimg-arm64.img"
    arch: "aarch64"

cpus: ${cpu}
memory: "${memory}MiB"
disk: "${disk}GiB"

mounts:
  - location: "${project_path}"
    mountPoint: "/workspace"
    writable: true
    virtiofs: true

# No other mounts — filesystem isolation
mountType: "virtiofs"

# Minimal SSH forwarding
ssh:
  localPort: 0
  forwardAgent: false
YAML

    limactl create --name "${vm_name}" "${lima_config}" 2>&1 || {
        log_error "Failed to create Lima VM"
        rm -rf "${lima_dir}"
        exit 3
    }

    limactl start "${vm_name}" 2>&1 || {
        log_error "Failed to start Lima VM"
        rm -rf "${lima_dir}"
        exit 3
    }

    rm -rf "${lima_dir}"
}

_provision_vm() {
    local vm_name="$1" runtime="$2" config_file="$3"

    # Build provisioning commands based on config
    local provision_script="#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo '>>> Updating packages...'
sudo apt-get update -qq

echo '>>> Installing base tools...'
sudo apt-get install -y -qq curl git build-essential ca-certificates iptables

echo '>>> Installing GitHub CLI...'
sudo mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg > /dev/null
sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
ARCH=\$(dpkg --print-architecture)
echo \"deb [arch=\${ARCH} signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\" | sudo tee /etc/apt/sources.list.d/github-cli.list > /dev/null
sudo apt-get update -qq
sudo apt-get install -y -qq gh

echo '>>> Configuring git to authenticate to GitHub via gh (uses GH_TOKEN)...'
id agent >/dev/null 2>&1 || sudo useradd -m -s /bin/bash agent
sudo -u agent -H git config --global credential.https://github.com.helper '!/usr/bin/gh auth git-credential'
sudo -u agent -H git config --global credential.https://gist.github.com.helper '!/usr/bin/gh auth git-credential'
"

    # Add language runtimes from config
    local node_ver python_ver go_ver rust_ver
    node_ver=$(parse_config "${config_file}" "provision.languages.node" "")
    python_ver=$(parse_config "${config_file}" "provision.languages.python" "")
    go_ver=$(parse_config "${config_file}" "provision.languages.go" "")
    rust_ver=$(parse_config "${config_file}" "provision.languages.rust" "")

    if [[ -n "${node_ver}" ]]; then
        provision_script+="
echo '>>> Installing Node.js ${node_ver}...'
curl -fsSL https://deb.nodesource.com/setup_${node_ver}.x | sudo -E bash -
sudo apt-get install -y -qq nodejs
"
    fi

    if [[ -n "${python_ver}" ]]; then
        provision_script+="
echo '>>> Installing Python ${python_ver}...'
sudo apt-get install -y -qq python3 python3-pip python3-venv
# The exact version is only packaged on some Ubuntu releases
if apt-cache show python${python_ver} >/dev/null 2>&1; then
    sudo apt-get install -y -qq python${python_ver} python${python_ver}-venv || true
else
    echo \"python${python_ver} is not packaged for this Ubuntu release; using \$(python3 --version)\"
fi
"
    fi

    if [[ -n "${go_ver}" ]]; then
        # Go's downloads are named for the full version: 1.22 is go1.22.0
        [[ "${go_ver}" =~ ^[0-9]+\.[0-9]+$ ]] && go_ver="${go_ver}.0"
        provision_script+="
echo '>>> Installing Go ${go_ver}...'
curl -fsSL https://go.dev/dl/go${go_ver}.linux-\$(dpkg --print-architecture).tar.gz | sudo tar -C /usr/local -xzf -
echo 'export PATH=\$PATH:/usr/local/go/bin' | sudo tee /etc/profile.d/go.sh
sudo ln -sf /usr/local/go/bin/go /usr/local/go/bin/gofmt /usr/local/bin/
"
    fi

    if [[ -n "${rust_ver}" ]]; then
        provision_script+="
echo '>>> Installing Rust ${rust_ver}...'
# Installed for the agent user (rustup installs per user), not the provisioning user
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sudo -u agent -H sh -s -- -y --default-toolchain ${rust_ver}
echo 'export PATH=\$PATH:/home/agent/.cargo/bin' | sudo tee /etc/profile.d/cargo.sh
"
    fi

    # Add AI agent CLIs
    local agents
    agents=$(parse_config_list "${config_file}" "provision" "agents")
    while IFS= read -r agent; do
        [[ -z "${agent}" ]] && continue
        case "${agent}" in
            claude)
                provision_script+="
echo '>>> Installing Claude Code CLI...'
if command -v npm &>/dev/null; then
    sudo npm install -g @anthropic-ai/claude-code 2>/dev/null || echo 'Claude Code install skipped (may need API key)'
else
    echo 'Skipping Claude Code — npm not available. Add node to provision.languages.'
fi
"
                ;;
            *)
                provision_script+="
echo '>>> Agent \"${agent}\" — manual installation required'
"
                ;;
        esac
    done <<< "${agents}"

    # Add extra packages
    local extra_pkgs
    extra_pkgs=$(parse_config_list "${config_file}" "provision" "extra_packages")
    if [[ -n "${extra_pkgs}" ]]; then
        local pkg_list
        pkg_list=$(echo "${extra_pkgs}" | tr '\n' ' ')
        provision_script+="
echo '>>> Installing extra packages: ${pkg_list}'
sudo apt-get install -y -qq ${pkg_list}
"
    fi

    # Run post-install script if specified
    local post_install
    post_install=$(parse_config "${config_file}" "provision.post_install" "")
    if [[ -n "${post_install}" ]]; then
        local script_path
        script_path=$(_config_relative "${config_file}" "${post_install}")
        if ! config_path_safe "${config_file}" "${script_path}"; then
            log_warn "Skipping post-install script"
        elif [[ -f "${script_path}" ]]; then
            log_step "Running post-install script: ${post_install}"
            provision_script+="
echo '>>> Running post-install script...'
$(cat "${script_path}")
"
        else
            log_warn "Post-install script not found: ${script_path}"
        fi
    fi

    provision_script+="
echo '>>> Provisioning complete!'
"

    # Execute provisioning inside the VM
    echo "${provision_script}" | vm_exec "${vm_name}" "${runtime}" bash || {
        log_error "Provisioning failed"
        exit 3
    }
}
