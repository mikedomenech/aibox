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

# Root script run in the VM.
# Args: protect_git protect_claude_settings [root]... -- [extra hidden file]... -- [extra read-only file]...
# Roots are the trees to scan: /workspace plus the mirrors (project_mirrors). Depth 6 reaches
# worktrees kept inside the project (.worktrees/<repo>/<branch>/.claude/settings.json). A
# read-only bind applies to one mount point only, so each mirror of the same files needs
# its own protection.
# A read-only bind covers one path. Renaming a directory above it (mv .claude .claude.old,
# then a fresh .claude/settings.json) would put new content at the path the Mac reads. So
# every directory between the root and a protected path is "pinned": bound onto itself,
# which makes it a mount point the agent can neither rename nor remove (EBUSY). The cost:
# rename(2) and hard links across a pinned directory's boundary fail with EXDEV (mv falls
# back to copying).
#
# Scripts named by hook commands in .claude/settings*.json are made read-only too, when
# they are files inside the project (best effort: it reads "command" strings).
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

ro_paths=(); hidden_paths=(); pinned=(); fail=0; repos=0

is_mounted() { findmnt -n --mountpoint "$1" >/dev/null 2>&1; }
# Pin every directory between the root that contains $1 and $1 itself (see above).
# --rbind keeps mounts already made below the directory visible.
pin_parents() {
    local r root="" d p
    for r in "${roots[@]}"; do
        case "$1" in "$r"/*) root="$r" ;; esac
    done
    [ -n "$root" ] || return 0
    d=$(dirname "$1")
    while [ "$d" != "$root" ] && [ "$d" != / ] && [ "$d" != . ]; do
        for p in ${pinned[@]+"${pinned[@]}"}; do [ "$p" = "$d" ] && return 0; done
        pinned+=("$d")
        if [ -L "$d" ]; then echo "symlink in the path of a protected file: $d" >&2; fail=1; return 0; fi
        # Private: OrbStack mounts are shared, and a mount made under a shared self-bind is
        # propagated back onto itself, leaving a second, writable copy on top of the
        # read-only one.
        is_mounted "$d" || { mount --rbind "$d" "$d" && mount --make-rprivate "$d"; } ||
            { echo "could not pin $d" >&2; fail=1; }
        d=$(dirname "$d")
    done
}
ro() {
    [ -e "$1" ] || return 0
    local p
    for p in ${ro_paths[@]+"${ro_paths[@]}"}; do [ "$p" = "$1" ] && return 0; done
    if [ -L "$1" ]; then echo "refusing to protect a symlink: $1" >&2; fail=1; return 0; fi
    ro_paths+=("$1")
    pin_parents "$1"
    is_mounted "$1" && return 0
    mount --bind "$1" "$1" && mount -o remount,bind,ro "$1" || { echo "could not protect $1" >&2; fail=1; }
}
hide() {
    [ -f "$1" ] || return 0
    hidden_paths+=("$1")
    pin_parents "$1"
    is_mounted "$1" && return 0
    mount --bind "$empty" "$1" || { echo "could not hide $1" >&2; fail=1; }
}
# Make the in-project scripts that a Claude settings file runs as hooks read-only.
# $1 is .../.claude/settings*.json; hook commands run from the folder above .claude.
hook_targets() {
    local base tok
    base=$(dirname "$(dirname "$1")")
    grep -o "\"command\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$1" 2>/dev/null |
        sed -e "s/^\"command\"[[:space:]]*:[[:space:]]*\"//" -e "s/\"\$//" |
        tr " \t;&|()<>" "\n\n\n\n\n\n\n\n\n" |
        sed -e "s/\\\\//g" -e "s/^\\\$CLAUDE_PROJECT_DIR\///" -e "s/^\\\${CLAUDE_PROJECT_DIR}\///" -e "s/^\.\///" |
        while IFS= read -r tok; do
            case "$tok" in ""|/*|-*|*..*) continue ;; esac
            [ -f "$base/$tok" ] && [ ! -L "$base/$tok" ] && echo "$base/$tok"
        done
}

prune="-name node_modules -o -name .venv -o -name venv -o -name target -o -name dist"

for ws in "${roots[@]}"; do
[ -d "$ws" ] || continue
if [ "$protect_git" = true ]; then
    while IFS= read -r g; do
        repos=$((repos + 1))
        [ -L "$g/hooks" ] || mkdir -p "$g/hooks"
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
        */.claude/settings.json|*/.claude/settings.local.json)
            if [ "$protect_claude" = true ]; then
                ro "$f"
                while IFS= read -r t; do ro "$t"; done < <(hook_targets "$f")
            fi ;;
        */.mcp.json)
            [ "$protect_claude" = true ] && ro "$f" ;;
    esac
done < <(find "$ws" -maxdepth 6 \( $prune -o -name .git \) -prune -o -type f \
    \( -name aibox.yaml -o -name .aibox-env -o -name .mcp.json \
       -o -path "*/.claude/settings.json" -o -path "*/.claude/settings.local.json" \) -print)
done
while [ $# -gt 0 ] && [ "$1" != -- ]; do hide "$1"; shift; done
[ "${1:-}" = -- ] && shift
for f in "$@"; do ro "$f"; done

# Verify. Check the mount flag, not `test -w`: on OrbStack'"'"'s virtiofs, access(2) reports
# read-only bind mounts as writable even though writes fail with EROFS.
for p in ${ro_paths[@]+"${ro_paths[@]}"}; do
    opts=$(findmnt -n -o OPTIONS --mountpoint "$p" 2>/dev/null | tail -1)
    case ",$opts," in
        *,ro,*) ;;
        *) echo "still writable: $p" >&2; fail=1 ;;
    esac
done
for p in ${pinned[@]+"${pinned[@]}"}; do
    is_mounted "$p" || { echo "not pinned: $p" >&2; fail=1; }
done
for p in ${hidden_paths[@]+"${hidden_paths[@]}"}; do
    if sudo -u agent test -r "$p" && [ -s "$p" ]; then echo "still readable: $p" >&2; fail=1; fi
done
[ "$fail" = 0 ] || exit 1
echo "repos=$repos paths=$(( ${#ro_paths[@]} + ${#hidden_paths[@]} ))"
'

# Path inside the VM of a host file that is in the project (nothing if it is outside).
# Uses the project root as mounted (/workspace, or a worktree's own path), not the
# caller's subfolder.
_vm_path_of() {
    local file="$1" project_path="$2" abs proj_phys vm_dir
    abs="$(cd -P "$(dirname "${file}")" && pwd)/$(basename "${file}")"
    proj_phys="$(cd -P "${project_path}" && pwd)"
    vm_dir=$(AIBOX_CALLER_DIR="" vm_workdir "${project_path}")
    case "${abs}" in
        "${proj_phys}"/*) echo "${vm_dir}/${abs#"${proj_phys}"/}" ;;
    esac
}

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
    local extra=() extra_ro=()
    local env_file vm_file
    env_file=$(config_env_file "${config_file}")
    if [[ -n "${env_file}" && -f "${env_file}" ]]; then
        vm_file=$(_vm_path_of "${env_file}" "${project_path}")
        [[ -n "${vm_file}" ]] && extra+=("${vm_file}")
    fi

    # The post_install script is run by `aibox setup` as a sudo-capable user, before the
    # host is hidden. An agent that could edit it would own the next VM you create.
    local post_install
    post_install=$(config_post_install "${config_file}")
    if [[ -n "${post_install}" && -f "${post_install}" ]]; then
        vm_file=$(_vm_path_of "${post_install}" "${project_path}")
        [[ -n "${vm_file}" ]] && extra_ro+=("${vm_file}")
    fi

    local out
    out=$(vm_exec "${vm_name}" "${runtime}" sudo bash -c "${_PROTECT_SCRIPT}" aibox-protect \
        "${protect_git}" "${protect_claude}" "${roots[@]}" -- ${extra[@]+"${extra[@]}"} -- ${extra_ro[@]+"${extra_ro[@]}"} 2>&1) || {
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
