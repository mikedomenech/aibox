#!/usr/bin/env bats
# test_worktree.bats — git worktree detection and VM naming (no VM required)

load test_helper

setup() {
    setup_test_project
    LIB_DIR="${AIBOX_DIR}/lib"
    source "${LIB_DIR}/common.sh"
    REPO="$(cd -P "${TEST_PROJECT_DIR}" && pwd)/repo"
    git init -q -b main "${REPO}"
    git -C "${REPO}" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    WT="$(cd -P "${TEST_PROJECT_DIR}" && pwd)/wt/feature"
    git -C "${REPO}" worktree add -q -b feature "${WT}"
}

teardown() {
    teardown_test_project
}

@test "worktree_info describes a linked worktree" {
    run worktree_info "${WT}"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "${REPO}" ]
    [ "${lines[1]}" = "${REPO}/.git" ]
    [ "${lines[2]}" = "${WT}" ]
}

@test "main checkout, subdirectory and non-repo are not worktrees" {
    run worktree_info "${REPO}"
    [ "$status" -ne 0 ]
    mkdir -p "${WT}/sub"
    run worktree_info "${WT}/sub"
    [ "$status" -ne 0 ]
    run worktree_info "${TEST_PROJECT_DIR}"
    [ "$status" -ne 0 ]
}

@test "bare repo worktrees are not treated as worktrees" {
    git clone -q --bare "${REPO}" "${TEST_PROJECT_DIR}/bare.git"
    git -C "${TEST_PROJECT_DIR}/bare.git" worktree add -q "${TEST_PROJECT_DIR}/bwt" main
    run worktree_info "${TEST_PROJECT_DIR}/bwt"
    [ "$status" -ne 0 ]
}

@test "a worktree shares its main checkout's VM name" {
    [ "$(get_vm_name "${WT}")" = "$(get_vm_name "${REPO}")" ]
    [[ "$(get_vm_name "${WT}")" == aibox-repo-* ]]
}

@test "vm_workdir is the worktree path, or /workspace" {
    [ "$(vm_workdir "${WT}")" = "${WT}" ]
    [ "$(vm_workdir "${REPO}")" = /workspace ]
}

@test "worktree_mirrors lists the common .git and the worktree" {
    run worktree_mirrors "${WT}"
    [ "${lines[0]}" = "${REPO}/.git" ]
    [ "${lines[1]}" = "${WT}" ]
    [ -z "$(worktree_mirrors "${REPO}")" ]
}

@test "Lima refuses worktrees; OrbStack and plain repos are fine" {
    run require_worktree_runtime "${WT}" lima
    [ "$status" -eq 1 ]
    [[ "$output" == *"only with OrbStack"* ]]
    run require_worktree_runtime "${WT}" orbstack
    [ "$status" -eq 0 ]
    run require_worktree_runtime "${REPO}" lima
    [ "$status" -eq 0 ]
}

@test "project_mirrors: the project itself, or a worktree's .git and path" {
    [ "$(project_mirrors "${REPO}")" = "${REPO}" ]
    run project_mirrors "${WT}"
    [ "${lines[0]}" = "${REPO}/.git" ]
    [ "${lines[1]}" = "${WT}" ]
}

@test "vm_workdir follows the caller into subfolders" {
    mkdir -p "${REPO}/sub/dir" "${WT}/pkg"
    AIBOX_CALLER_DIR="${REPO}/sub/dir" run vm_workdir "${REPO}"
    [ "$output" = /workspace/sub/dir ]
    AIBOX_CALLER_DIR="${WT}/pkg" run vm_workdir "${WT}"
    [ "$output" = "${WT}/pkg" ]
    AIBOX_CALLER_DIR="/somewhere/else" run vm_workdir "${REPO}"
    [ "$output" = /workspace ]
}

@test "aibox finds aibox.yaml in a parent folder" {
    printf 'runtime: lima\n' > "${TEST_PROJECT_DIR}/aibox.yaml"
    mkdir -p "${TEST_PROJECT_DIR}/a/b"
    cd "${TEST_PROJECT_DIR}/a/b"
    # status reads the config before touching any VM; the parent config must be the one used
    run "${AIBOX_BIN}" status
    [[ "$output" != *"Config file not found"* ]]
    cd "${TEST_PROJECT_DIR}/repo"
    rm "${TEST_PROJECT_DIR}/aibox.yaml"
    run "${AIBOX_BIN}" status
    [[ "$output" == *"Config file not found"* ]]
}
