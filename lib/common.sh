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
#     Status    Already running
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
    echo -e "  ${DIM}Status${NC}    ${dot_color}${label}${NC}"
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
# e.g., /Users/dev/my-project → aibox-my-project-1a2b3c4d
# The suffix is a hash of the absolute path, so two projects with the same directory
# name (~/a/web, ~/b/web) get different VMs.
#
# Pass the runtime to keep using a VM created by older aibox versions, which were named
# without the suffix (aibox-my-project), as long as no suffixed VM exists yet. Every
# command passes it, so an existing VM keeps working and `setup` reports it as existing
# instead of creating a second one. `aibox teardown && aibox setup` migrates to the new name.
get_vm_name() {
    local project_path="${1:-.}"
    local runtime="${2:-}"
    local abs_path
    abs_path="$(cd "${project_path}" && pwd)"
    local dir_name
    dir_name="$(basename "${abs_path}")"
    # Sanitize: lowercase, replace non-alphanumeric with hyphens
    local base
    base="aibox-$(echo "${dir_name}" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g')"
    # cksum is POSIX (no shasum/sha1sum differences between macOS and Linux)
    local hash
    hash=$(printf '%s' "${abs_path}" | cksum | awk '{printf "%08x", $1}')
    local name="${base}-${hash}"

    if [[ -n "${runtime}" ]] && ! vm_exists "${name}" "${runtime}" && vm_exists "${base}" "${runtime}"; then
        name="${base}"
    fi
    echo "${name}"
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

# List VMs for a runtime (first column is the name, the line includes the state)
_vm_list() {
    case "$1" in
        orbstack) orb list 2>/dev/null ;;
        lima)     limactl list 2>/dev/null ;;
    esac
}

# Check if VM exists. Matches the whole name, so aibox-web does not match aibox-web-1a2b3c4d.
# awk reads all input, so there is no SIGPIPE under pipefail (unlike grep -q).
vm_exists() {
    local vm_name="$1"
    local runtime="$2"
    _vm_list "${runtime}" | awk -v n="${vm_name}" '$1 == n { found = 1 } END { exit !found }'
}

# Check if VM is running (OrbStack prints "running", Lima "Running")
vm_is_running() {
    local vm_name="$1"
    local runtime="$2"
    _vm_list "${runtime}" | awk -v n="${vm_name}" '$1 == n && tolower($0) ~ /running/ { found = 1 } END { exit !found }'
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
# ~/.claude in the VM is a plain directory on the VM's disk, filled by
# sync_claude_config on start. It is NOT the host's ~/.claude: a writable host ~/.claude
# would let the agent add hooks to your host settings.json, which run on your Mac the
# next time you use Claude Code there. Older aibox versions bind-mounted it; that mount
# and its fstab line are removed here.
#
# history_src (host path, optional) is bind-mounted read-write as ~/.claude/projects so
# conversation history (/resume) survives teardown. By default it is
# ~/.aibox-data/history/<vm>, a folder Claude on the host never reads (see
# prepare_history_dir).
#
# Order matters: bind the project and history out of /mnt/mac BEFORE hiding /mnt/mac.
# If the history bind is missing or changed but /mnt/mac is already hidden (VM was
# secured before), the host path is unreachable: exit 42, and the caller restarts the VM.
apply_fs_isolation() {
    local vm_name="$1" project_path="$2" history_src="${3:-}"
    local host_user
    host_user="$(id -un)"
    local host_mounts="${AIBOX_HOST_MOUNTS[*]}"

    orb run -m "${vm_name}" sudo bash -c "
        set -e
        # Drop fstab lines written by older aibox versions: tmpfs overlays (never took
        # effect) and the read-write bind of the whole host ~/.claude
        sed -i -E '\\#^tmpfs (${host_mounts// /|}) tmpfs #d' /etc/fstab 2>/dev/null || true
        sed -i '\\# /home/agent/.claude none bind #d' /etc/fstab 2>/dev/null || true

        mkdir -p /workspace
        if ! mountpoint -q /workspace; then
            mount --bind '/mnt/mac${project_path}' /workspace
        fi

        # VM-local ~/.claude: unmount the old bind of the whole host dir
        if mountpoint -q /home/agent/.claude && ! mountpoint -q /home/agent/.claude/projects; then
            umount -l /home/agent/.claude
        elif mountpoint -q /home/agent/.claude; then
            umount -l /home/agent/.claude/projects
            umount -l /home/agent/.claude
        fi
        install -d -o agent -g agent -m 700 /home/agent/.claude

        # History: bind history_src as ~/.claude/projects (marker records the source)
        hist_dir=/home/agent/.claude/projects
        hist_marker=/var/lib/aibox/history-src
        hist_want='${history_src}'
        hist_have=\$(cat \"\${hist_marker}\" 2>/dev/null || true)
        if [ -n \"\${hist_want}\" ]; then
            if ! mountpoint -q \"\${hist_dir}\" || [ \"\${hist_have}\" != \"\${hist_want}\" ]; then
                top=\$(findmnt -n -o FSTYPE --mountpoint /mnt/mac 2>/dev/null | tail -1)
                if [ \"\${top}\" = tmpfs ]; then exit 42; fi
                if mountpoint -q \"\${hist_dir}\"; then umount -l \"\${hist_dir}\"; fi
                install -d -o agent -g agent -m 700 \"\${hist_dir}\"
                mount --bind \"/mnt/mac\${hist_want}\" \"\${hist_dir}\"
                install -d -m 700 /var/lib/aibox
                echo \"\${hist_want}\" > \"\${hist_marker}\"
            fi
        elif mountpoint -q \"\${hist_dir}\"; then
            umount -l \"\${hist_dir}\"
            rm -f \"\${hist_marker}\"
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
        # that one path on the tmpfs as a symlink to the VM's ~/.claude.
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
        # ~/.claude must be VM-local, never the host's (a reboot of an older VM re-binds it)
        if mountpoint -q /home/agent/.claude; then exit 1; fi
        exit 0
    " 2>/dev/null
}

# Verify the default-deny network rules are in place, for IPv4 and (if the VM has an
# IPv6 stack) IPv6.
check_network_rules() {
    local vm_name="$1" runtime="$2"
    vm_exec "${vm_name}" "${runtime}" sudo iptables -S OUTPUT 2>/dev/null | grep -- '-p tcp -j DROP' >/dev/null || return 1
    vm_exec "${vm_name}" "${runtime}" sudo bash -c \
        '[ ! -e /proc/net/if_inet6 ] || ip6tables -S OUTPUT 2>/dev/null | grep -q -- "-p tcp -j REJECT"' 2>/dev/null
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
