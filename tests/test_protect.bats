#!/usr/bin/env bats
# test_protect.bats — Host-side protections against the agent planting host-run code,
# VM naming, and generated network rules (no VM required)

load test_helper

setup() {
    setup_test_project
    LIB_DIR="${AIBOX_DIR}/lib"
    # shellcheck source=../lib/common.sh
    source "${LIB_DIR}/common.sh"
    # shellcheck source=../lib/config.sh
    source "${LIB_DIR}/config.sh"
    # Fake orb: two VMs, aibox-web (running) and aibox-webapp (stopped)
    mkdir -p "${TEST_PROJECT_DIR}/fakebin"
    printf '#!/bin/sh\n[ "$1" = list ] && printf "NAME STATE\\naibox-web running\\naibox-webapp stopped\\n"\n' \
        > "${TEST_PROJECT_DIR}/fakebin/orb"
    chmod +x "${TEST_PROJECT_DIR}/fakebin/orb"
    PATH="${TEST_PROJECT_DIR}/fakebin:${PATH}"
}

teardown() {
    teardown_test_project
}

@test "VM names differ for projects with the same directory name" {
    mkdir -p a/web b/web
    a=$(get_vm_name a/web)
    b=$(get_vm_name b/web)
    [ "${a}" != "${b}" ]
    [[ "${a}" == aibox-web-* ]]
    [ "$(get_vm_name a/web)" = "${a}" ]
}

@test "an existing VM with the old unsuffixed name keeps being used" {
    mkdir -p web
    [ "$(get_vm_name web orbstack)" = "aibox-web" ]
}

@test "vm_exists and vm_is_running match whole names" {
    vm_exists aibox-web orbstack
    ! vm_exists aibox-we orbstack || false
    ! vm_exists aibox-web-1a2b3c4d orbstack || false
    vm_is_running aibox-web orbstack
    ! vm_is_running aibox-webapp orbstack || false
}

@test "env file inside the project is used" {
    printf 'x: 1\n' > aibox.yaml
    echo A=1 > .aibox-env
    [ "$(config_env_file aibox.yaml)" = ".aibox-env" ]
}

@test "env file that is a symlink is refused" {
    printf 'env_file: link.env\n' > aibox.yaml
    echo secret > "${BATS_TEST_TMPDIR}/outside"
    ln -s "${BATS_TEST_TMPDIR}/outside" link.env
    [ -z "$(config_env_file aibox.yaml 2>/dev/null)" ]
}

@test "env file outside the project is refused" {
    mkdir proj
    printf 'env_file: ../outside.env\n' > proj/aibox.yaml
    echo A=1 > outside.env
    cd proj
    [ -z "$(config_env_file aibox.yaml 2>/dev/null)" ]
}

@test "env files cannot set variables that change host behavior" {
    env_name_allowed DATABASE_URL
    env_name_allowed GH_TOKEN
    ! env_name_allowed PATH || false
    ! env_name_allowed BASH_ENV || false
    ! env_name_allowed DYLD_INSERT_LIBRARIES || false
    ! env_name_allowed LD_PRELOAD || false
    ! env_name_allowed ORBENV || false
    ! env_name_allowed "1BAD" || false
}

@test "network rules default-deny IPv6 as well as IPv4" {
    # shellcheck source=../lib/network.sh
    source "${LIB_DIR}/network.sh"
    printf 'network:\n  allow_defaults: false\n' > aibox.yaml
    vm_exec() { shift 2; printf '%s\n' "$3" > rules.txt; }
    apply_network_rules vm orbstack aibox.yaml
    grep -q 'iptables -A OUTPUT -p tcp -j DROP' rules.txt
    grep -q 'ip6tables -A OUTPUT -p tcp -j REJECT' rules.txt
    grep -q 'ip6tables -A OUTPUT -p udp -j REJECT' rules.txt
    bash -n rules.txt
}

@test "history folder is outside ~/.claude, seeded once from /workspace sessions" {
    # shellcheck source=../lib/start.sh
    source "${LIB_DIR}/start.sh"
    HOME="${TEST_PROJECT_DIR}/home"
    mkdir -p "${HOME}/.claude/projects/-workspace/memory" "${HOME}/.claude/projects/-Users-me-other"
    echo note > "${HOME}/.claude/projects/-workspace/memory/MEMORY.md"

    prepare_history_dir aibox-w-1
    [ "${AIBOX_HISTORY_DIR}" = "${HOME}/.aibox-data/history/aibox-w-1" ]
    [ -f "${AIBOX_HISTORY_DIR}/-workspace/memory/MEMORY.md" ]
    [ ! -e "${AIBOX_HISTORY_DIR}/-Users-me-other" ]

    # Not re-seeded: later host changes don't overwrite VM history
    echo changed > "${HOME}/.claude/projects/-workspace/memory/MEMORY.md"
    prepare_history_dir aibox-w-1
    [ "$(cat "${AIBOX_HISTORY_DIR}/-workspace/memory/MEMORY.md")" = note ]
}

