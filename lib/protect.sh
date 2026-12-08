#!/usr/bin/env bash
# protect.sh — Stop the agent from planting code that later runs on the host
#
# The project directory is shared read-write with the host. Some files in it are run or
# read by the HOST, not the VM. If the agent could edit them, it could get code running
# on your Mac without escaping the VM:
#
#   .git/config, .git/hooks       git on the host runs hooks, core.fsmonitor, core.hooksPath …
#   core.hooksPath dir (husky)    same, when hooks live in the worktree
#   .claude/settings*.json        Claude Code hooks, when you run Claude on the host
#   .mcp.json                     stdio MCP server commands, same
#   aibox.yaml                    read by aibox on the host (env_file, post_install, project_path …)
#   .aibox-env                    read by aibox on the host, and holds secrets
#
# apply_project_protection makes these read-only inside the VM (bind mount onto itself,
# remounted ro) and hides .aibox-env behind an empty mode-000 file. Mounts are VM-side
# only: nothing changes on the host. It runs on every start and exec, so repos the agent
# created since the last command are covered too. Files that don't exist yet can't be
# protected this way; aibox's host-side checks (config_path_safe, env_name_allowed) are
# the backstop for its own config.
#
# Limits: git commands that write .git/config fail in the VM (git push -u, git remote add,
# branch tracking, gh pr checkout). Use `git push origin HEAD`, or turn protection off
# with protect.git: false. Anything else you run on the host from an agent-edited project
# (npm scripts, Makefiles, .envrc, editor tasks) is still code the agent wrote.

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"

# Root script run in the VM. Args: protect_git protect_claude_settings [root]... -- [extra hidden file]...
# Roots are the trees to scan: /workspace plus the mirrors (project_mirrors). Depth 6 reaches
# worktrees kept inside the project (.worktrees/<repo>/<branch>/.claude/settings.json). A
# read-only bind applies to one mount point only, so each mirror of the same files needs
# its own protection.
# Prints "repos=N paths=M" on success. Exits 1 if anything is still writable by agent.
# shellcheck disable=SC2016  # expanded in the VM, not here
_PROTECT_SCRIPT='
protect_git="$1"; protect_claude="$2"; shift 2
roots=()
while [ $# -gt 0 ] && [ "$1" != -- ]; do roots+=("$1"); shift; done
[ "${1:-}" = -- ] && shift
[ ${#roots[@]} -gt 0 ] || roots=(/workspace)
empty=/var/lib/aibox/empty
install -d -m 700 /var/lib/aibox
[ -f "$empty" ] || { : > "$empty"; chmod 000 "$empty"; }

ro_paths=(); hidden_paths=(); fail=0; repos=0

is_mounted() { findmnt -n --mountpoint "$1" >/dev/null 2>&1; }
ro() {
    [ -e "$1" ] || return 0
    local p
    for p in ${ro_paths[@]+"${ro_paths[@]}"}; do [ "$p" = "$1" ] && return 0; done
    ro_paths+=("$1")
    is_mounted "$1" && return 0
    mount --bind "$1" "$1" && mount -o remount,bind,ro "$1" || { echo "could not protect $1" >&2; fail=1; }
}
hide() {
    [ -f "$1" ] || return 0
    hidden_paths+=("$1")
    is_mounted "$1" && return 0
    mount --bind "$empty" "$1" || { echo "could not hide $1" >&2; fail=1; }
}

prune="-name node_modules -o -name .venv -o -name venv -o -name target -o -name dist"

for ws in "${roots[@]}"; do
[ -d "$ws" ] || continue
if [ "$protect_git" = true ]; then
    while IFS= read -r g; do
        repos=$((repos + 1))
        mkdir -p "$g/hooks"
        ro "$g/hooks"
        while IFS= read -r f; do ro "$f"; done < <(
            find "$g" -maxdepth 4 -path "$g/objects" -prune -o \
                \( -name config -o -name config.worktree \) -type f -print)
        while IFS= read -r h; do ro "$h"; done < <(
            find "$g/modules" "$g/worktrees" -maxdepth 3 -name hooks -type d 2>/dev/null)
        hp=$(git config --file "$g/config" core.hooksPath 2>/dev/null || true)
        if [ -n "$hp" ]; then
            case "$hp" in /*) ;; *) hp="$(dirname "$g")/$hp" ;; esac
            ro "$hp"
        fi
    done < <(find "$ws" -maxdepth 6 \( $prune \) -prune -o -name .git -type d -print -prune)
fi

while IFS= read -r f; do
    case "$f" in
        */.aibox-env) hide "$f" ;;
        */aibox.yaml) ro "$f" ;;
        */.claude/settings.json|*/.claude/settings.local.json|*/.mcp.json)
            [ "$protect_claude" = true ] && ro "$f" ;;
    esac
done < <(find "$ws" -maxdepth 6 \( $prune -o -name .git \) -prune -o -type f \
    \( -name aibox.yaml -o -name .aibox-env -o -name .mcp.json \
       -o -path "*/.claude/settings.json" -o -path "*/.claude/settings.local.json" \) -print)
done
for f in "$@"; do hide "$f"; done

# Verify. Check the mount flag, not `test -w`: on OrbStack'"'"'s virtiofs, access(2) reports
# read-only bind mounts as writable even though writes fail with EROFS.
for p in ${ro_paths[@]+"${ro_paths[@]}"}; do
    opts=$(findmnt -n -o OPTIONS --mountpoint "$p" 2>/dev/null | tail -1)
    case ",$opts," in
        *,ro,*) ;;
        *) echo "still writable: $p" >&2; fail=1 ;;
    esac
done
for p in ${hidden_paths[@]+"${hidden_paths[@]}"}; do
    if sudo -u agent test -r "$p" && [ -s "$p" ]; then echo "still readable: $p" >&2; fail=1; fi
done
[ "$fail" = 0 ] || exit 1
echo "repos=$repos paths=$(( ${#ro_paths[@]} + ${#hidden_paths[@]} ))"
'

# Apply the protections. Prints a one-line summary; returns 1 if anything failed.
apply_project_protection() {
    local vm_name="$1" runtime="$2" config_file="$3" project_path="$4"
    # Trees to protect: /workspace, plus the mirrored .git dir and worktree for a worktree
    local roots=(/workspace) m
    while IFS= read -r m; do [[ -n "${m}" ]] && roots+=("${m}"); done <<< "$(project_mirrors "${project_path}")"

    local protect_git protect_claude
    protect_git=$(parse_config "${config_file}" "protect.git" "true")
    protect_claude=$(parse_config "${config_file}" "protect.claude_settings" "true")

    # A custom env_file inside the project is hidden too (the default .aibox-env is
    # found by name). Map its host path to the project's path in the VM
    local extra=()
    local env_file env_abs
    env_file=$(config_env_file "${config_file}")
    if [[ -n "${env_file}" && -f "${env_file}" ]]; then
        env_abs="$(cd -P "$(dirname "${env_file}")" && pwd)/$(basename "${env_file}")"
        local proj_phys vm_dir
        proj_phys="$(cd -P "${project_path}" && pwd)"
        vm_dir=$(vm_workdir "${project_path}")
        case "${env_abs}" in
            "${proj_phys}"/*) extra+=("${vm_dir}/${env_abs#"${proj_phys}"/}") ;;
            "${project_path}"/*) extra+=("${vm_dir}/${env_abs#"${project_path}"/}") ;;
        esac
    fi

    local out
    out=$(vm_exec "${vm_name}" "${runtime}" sudo bash -c "${_PROTECT_SCRIPT}" aibox-protect \
        "${protect_git}" "${protect_claude}" "${roots[@]}" -- ${extra[@]+"${extra[@]}"} 2>&1) || {
        printf '%s\n' "${out}" >&2
        return 1
    }
    printf '%s\n' "${out}" | tail -1
}

# Warn when aibox itself runs from a directory the agent can edit: the agent could change
# aibox's own code, which runs on the host.
warn_if_aibox_in_project() {
    local project_path="$1"
    local aibox_dir
    aibox_dir="$(cd -P "${AIBOX_DIR}" 2>/dev/null && pwd)" || return 0
    case "${aibox_dir}/" in
        "${project_path}/"*)
            log_warn "aibox is running from ${aibox_dir}, inside the project the agent can edit."
            log_warn "Its code runs on your Mac. Use the installed copy (./install.sh) and review changes before reinstalling."
            ;;
    esac
}
