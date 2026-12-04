#!/usr/bin/env bash
# common.sh — Shared utilities for aibox

# Colors (disabled if not a terminal)
if [[ -t 1 ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    BOLD='\033[1m'
    DIM='\033[2m'
    NC='\033[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' BOLD='' DIM='' NC=''
fi

# Host filesystem mount points to hide inside OrbStack VMs
# OrbStack exposes the host at /mnt/mac AND at native macOS paths
AIBOX_HOST_MOUNTS=(/mnt/mac /Users /Volumes /Applications /Library /private)

log_info() {
    echo -e "${BLUE}▸${NC} $*"
}

log_success() {
    echo -e "${GREEN}✓${NC} $*"
}

log_warn() {
    echo -e "  ${YELLOW}⚠${NC} $*" >&2
}

log_error() {
    echo -e "${RED}✗${NC} $*" >&2
}

# Labeled VM summary at the top of a command:
#   aibox
#     VM        aibox-claude
#     Runtime   OrbStack
#     Status    ● Already running
# state: running (green) | starting (yellow) | stopped (red); label is free text
log_vm_header() {
    local vm_name="$1" runtime="$2" state="$3" label="$4"
    local runtime_name dot_color
    case "${runtime}" in
        orbstack) runtime_name="OrbStack" ;;
        lima)     runtime_name="Lima" ;;
        *)        runtime_name="${runtime}" ;;
    esac
    case "${state}" in
        running)  dot_color="${GREEN}" ;;
        starting) dot_color="${YELLOW}" ;;
        *)        dot_color="${RED}" ;;
    esac
    echo ""
    echo -e "${BOLD}aibox${NC}"
    echo -e "  ${DIM}VM${NC}        ${BOLD}${vm_name}${NC}"
    echo -e "  ${DIM}Runtime${NC}   ${BLUE}${runtime_name}${NC}"
    echo -e "  ${DIM}Status${NC}    ${dot_color}● ${label}${NC}"
    echo ""
}

# Checklist item: "  ✓ Filesystem isolated — host files hidden"
log_check() {
    local text="$1" detail="${2:-}"
    echo -e "  ${GREEN}✓${NC} ${text}${detail:+${DIM} — ${detail}${NC}}"
}

# Closing line: "Ready in 2s  →  aibox exec claude"
log_footer() {
    echo ""
    echo -e "${GREEN}${BOLD}$1${NC}${2:+${DIM}  →  $2${NC}}"
    echo ""
}

log_step() {
    echo -e "  ${BOLD}$*${NC}"
}

# Derive a stable VM name from the project directory
# e.g., /Users/dev/my-project → aibox-my-project
get_vm_name() {
    local project_path="${1:-.}"
    local abs_path
    abs_path="$(cd "${project_path}" && pwd)"
    local dir_name
    dir_name="$(basename "${abs_path}")"
    # Sanitize: lowercase, replace non-alphanumeric with hyphens
    echo "aibox-$(echo "${dir_name}" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g')"
}

# Detect which VM runtime is available
# Returns: "orbstack", "lima", or exits with error
detect_runtime() {
    local preferred="${1:-auto}"

    if [[ "${preferred}" != "auto" ]]; then
        case "${preferred}" in
            orbstack)
                if command -v orb &>/dev/null; then
                    echo "orbstack"
                    return 0
                fi
                log_error "OrbStack not found. Install: brew install orbstack"
                return 1
                ;;
            lima)
                if command -v limactl &>/dev/null; then
                    echo "lima"
                    return 0
                fi
                log_error "Lima not found. Install: brew install lima"
                return 1
                ;;
            *)
                log_error "Unknown runtime: ${preferred}. Use 'orbstack' or 'lima'."
                return 1
                ;;
        esac
    fi

    # Auto-detect: prefer OrbStack
    if command -v orb &>/dev/null; then
        if ! orb list &>/dev/null; then
            log_error "OrbStack is installed but not running. Open OrbStack.app first."
            return 1
        fi
        echo "orbstack"
        return 0
    fi

    if command -v limactl &>/dev/null; then
        if ! limactl list &>/dev/null; then
            log_error "Lima is installed but the daemon isn't running. Run: limactl start"
            return 1
        fi
        echo "lima"
        return 0
    fi

    log_error "No VM runtime found. Install one of:"
    log_error "  brew install orbstack    (recommended — faster startup)"
    log_error "  brew install lima        (open source alternative)"
    return 1
}

# Check if VM exists
# Note: uses grep without -q to avoid SIGPIPE with pipefail
vm_exists() {
    local vm_name="$1"
    local runtime="$2"

    case "${runtime}" in
        orbstack)
            orb list 2>/dev/null | grep "^${vm_name}" >/dev/null 2>&1
            ;;
        lima)
            limactl list 2>/dev/null | grep "^${vm_name}" >/dev/null 2>&1
            ;;
    esac
}

# Check if VM is running
vm_is_running() {
    local vm_name="$1"
    local runtime="$2"

    case "${runtime}" in
        orbstack)
            orb list 2>/dev/null | grep "^${vm_name}" 2>/dev/null | grep "running" >/dev/null 2>&1
            ;;
        lima)
            limactl list 2>/dev/null | grep "^${vm_name}" 2>/dev/null | grep "Running" >/dev/null 2>&1
            ;;
    esac
}

# Execute a command inside the VM
vm_exec() {
    local vm_name="$1"
    local runtime="$2"
    shift 2

    case "${runtime}" in
        orbstack)
            orb run -m "${vm_name}" "$@"
            ;;
        lima)
            limactl shell "${vm_name}" "$@"
            ;;
    esac
}

# Check VM is responsive (handles post-sleep, crash recovery)
# Retries a few times since VMs may need a moment after wake
vm_health_check() {
    local vm_name="$1"
    local runtime="$2"
    local retries=3
    local delay=2

    for ((i = 1; i <= retries; i++)); do
        if vm_exec "${vm_name}" "${runtime}" true 2>/dev/null; then
            return 0
        fi
        if [[ "${i}" -lt "${retries}" ]]; then
            sleep "${delay}"
        fi
    done
    return 1
}

# Apply OrbStack filesystem isolation (idempotent — safe to run on every start/exec)
#
# OrbStack auto-mounts the host at /mnt/mac and at native macOS paths, and re-creates
# those mounts on every boot AFTER /etc/fstab is processed. So tmpfs overlays can't be
# persisted in fstab — they must be re-applied whenever the VM (re)starts, including
# when OrbStack starts it on its own.
#
# Order matters: bind the project and ~/.claude out of /mnt/mac BEFORE hiding /mnt/mac.
apply_fs_isolation() {
    local vm_name="$1" project_path="$2"
    local host_user
    host_user="$(id -un)"
    local host_mounts="${AIBOX_HOST_MOUNTS[*]}"

    orb run -m "${vm_name}" sudo bash -c "
        set -e
        # Drop tmpfs lines written by older aibox versions — they never took effect
        sed -i -E '\\#^tmpfs (${host_mounts// /|}) tmpfs #d' /etc/fstab 2>/dev/null || true

        mkdir -p /workspace /home/agent/.claude
        if ! mountpoint -q /workspace; then
            mount --bind '/mnt/mac${project_path}' /workspace
        fi
        if ! mountpoint -q /home/agent/.claude && [ -d '/mnt/mac/Users/${host_user}/.claude' ]; then
            mount --bind '/mnt/mac/Users/${host_user}/.claude' /home/agent/.claude
        fi

        # Hide every host mount behind an empty, mode-000 tmpfs (unless it already is)
        for m in ${host_mounts}; do
            [ -d \"\${m}\" ] || continue
            top=\$(findmnt -n -o FSTYPE --mountpoint \"\${m}\" 2>/dev/null | tail -1)
            if [ \"\${top}\" != tmpfs ]; then
                mount -t tmpfs -o size=1M,mode=000 tmpfs \"\${m}\"
            fi
        done

        # Claude Code config stores host paths (/Users/<user>/.claude/...). Recreate just
        # that one path on the tmpfs as a symlink to the bind-mounted ~/.claude.
        # Directories are execute-only (111): traversable, not listable.
        chmod 755 /Users
        mkdir -p '/Users/${host_user}'
        ln -sfn /home/agent/.claude '/Users/${host_user}/.claude'
        chmod 111 '/Users/${host_user}' /Users
    "
}

# Verify the unprivileged agent user cannot see the host filesystem.
# Returns 0 if isolated, 1 if any host mount is readable.
check_fs_isolation() {
    local vm_name="$1" runtime="$2"
    [[ "${runtime}" == "orbstack" ]] || return 0  # Lima only mounts the project dir

    local host_mounts="${AIBOX_HOST_MOUNTS[*]}"
    orb run -m "${vm_name}" sudo -u agent bash -c "
        for m in ${host_mounts}; do
            if [ -d \"\${m}\" ] && ls \"\${m}\" >/dev/null 2>&1; then exit 1; fi
        done
        exit 0
    " 2>/dev/null
}

# Verify the default-deny network rules are in place.
check_network_rules() {
    local vm_name="$1" runtime="$2"
    vm_exec "${vm_name}" "${runtime}" sudo iptables -S OUTPUT 2>/dev/null | grep -- '-p tcp -j DROP' >/dev/null
}

# Get elapsed time in human-readable format
format_duration() {
    local seconds="$1"
    if [[ "${seconds}" -lt 60 ]]; then
        echo "${seconds}s"
    elif [[ "${seconds}" -lt 3600 ]]; then
        echo "$((seconds / 60))m $((seconds % 60))s"
    else
        echo "$((seconds / 3600))h $((seconds % 3600 / 60))m"
    fi
}

# Require a config file, exit if not found
require_config() {
    local config_path="${1:-aibox.yaml}"
    if [[ ! -f "${config_path}" ]]; then
        log_error "Config file not found: ${config_path}"
        log_error "Run 'aibox init' to create one."
        exit 1
    fi
}
