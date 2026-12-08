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
    unset AIBOX_DATA_DIR   # this test is about the default location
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


@test "a VM only accepts the config file it was set up with" {
    export AIBOX_DATA_DIR="${TEST_PROJECT_DIR}/data"
    mkdir -p proj/sub
    printf 'x: 1\n' > proj/aibox.yaml
    printf 'project_path: ..\n' > proj/sub/aibox.yaml
    register_config aibox-t-1 proj/aibox.yaml
    require_registered_config aibox-t-1 proj/aibox.yaml
    # A config planted in a subfolder that points back at the same project is refused
    [ "$(resolve_project_path proj/sub/aibox.yaml)" = "$(resolve_project_path proj/aibox.yaml)" ]
    run require_registered_config aibox-t-1 proj/sub/aibox.yaml
    [ "$status" -eq 1 ]
    [[ "$output" == *"was not set up with this config file"* ]]

    # An identical copy (a worktree's checkout of the same file) is accepted
    mkdir wt && cp proj/aibox.yaml wt/aibox.yaml
    require_registered_config aibox-t-1 wt/aibox.yaml
    # trust-config adds a second file without dropping the first
    register_config aibox-t-1 proj/sub/aibox.yaml 1
    require_registered_config aibox-t-1 proj/sub/aibox.yaml
    require_registered_config aibox-t-1 proj/aibox.yaml
}

@test "a VM without a record adopts its config on start only" {
    export AIBOX_DATA_DIR="${TEST_PROJECT_DIR}/data"
    printf 'x: 1\n' > aibox.yaml
    require_registered_config aibox-t-2 aibox.yaml          # exec: no record, no adoption
    [ ! -e "${AIBOX_DATA_DIR}/vms/aibox-t-2/config" ]
    require_registered_config aibox-t-2 aibox.yaml 1        # start
    [ "$(cat "${AIBOX_DATA_DIR}/vms/aibox-t-2/config")" = "$(pwd -P)/aibox.yaml" ]
}

@test "project_path and env_file are relative to the config file, not the caller" {
    mkdir -p proj/app elsewhere
    printf 'project_path: app\n' > proj/aibox.yaml
    echo A=1 > proj/.aibox-env
    want="$(cd proj/app && pwd)"
    cd elsewhere
    [ "$(resolve_project_path ../proj/aibox.yaml)" = "${want}" ]
    [ "$(config_env_file ../proj/aibox.yaml)" = "../proj/.aibox-env" ]
}

@test "resource limits must be plain numbers" {
    printf 'resources:\n  cpu: four\n' > aibox.yaml
    run validate_config aibox.yaml
    [ "$status" -ne 0 ]
    printf 'resources:\n  cpu: a[$(touch pwned)]\n' > aibox.yaml
    run validate_config aibox.yaml
    [ "$status" -ne 0 ]
    [ ! -e pwned ]
    printf 'resources:\n  cpu: 2\n  memory: 2048\n  disk: 10\n' > aibox.yaml
    validate_config aibox.yaml
}

@test "values written to profile.d are quoted, so they are data" {
    # shellcheck source=../lib/start.sh
    source "${LIB_DIR}/start.sh"
    printf 'env:\n  static:\n    GREETING: "hello world"\n' > aibox.yaml
    printf 'A=$(touch pwned)\nB=it'"'"'s here\nPATH=/evil\n' > .aibox-env
    vm_exec() { cat > env.sh; }
    _inject_env_vars vm orbstack aibox.yaml >/dev/null 2>&1
    ( source ./env.sh
      [ "${A}" = '$(touch pwned)' ]
      [ "${B}" = "it's here" ]
      [ "${GREETING}" = "hello world" ] )
    [ ! -e pwned ]
    ! grep -q evil env.sh || false
}

@test "network rules: policy DROP before the flush, DNS only to the VM's resolvers" {
    # shellcheck source=../lib/network.sh
    source "${LIB_DIR}/network.sh"
    printf 'network:\n  allow_defaults: false\n  allow:\n    - host: "bad;host"\n      port: 443\n    - host: "ok.example"\n      port: 1;id\n' > aibox.yaml
    vm_exec() {
        shift 2
        case "$3" in
            *resolv.conf*) printf '10.0.0.53\nfd07::53\n' ;;
            *) printf '%s\n' "$3" | tr ';' '\n' > rules.txt ;;
        esac
    }
    apply_network_rules vm orbstack aibox.yaml 2>/dev/null
    [ "$(grep -n 'iptables -P OUTPUT DROP' rules.txt | head -1 | cut -d: -f1)" -lt "$(grep -n 'iptables -F OUTPUT' rules.txt | head -1 | cut -d: -f1)" ]
    grep -q 'iptables -A OUTPUT -p udp -d 10.0.0.53 --dport 53 -j ACCEPT' rules.txt
    grep -q 'ip6tables -A OUTPUT -p tcp -d fd07::53 --dport 53 -j ACCEPT' rules.txt
    ! grep -q -- '-p tcp --dport 53 -j ACCEPT' rules.txt || false
    ! grep -q 'bad' rules.txt || false
    ! grep -qw 'id' rules.txt || false
}

@test "claude sync leaves prompt history and other projects on the Mac" {
    # shellcheck source=../lib/start.sh
    source "${LIB_DIR}/start.sh"
    HOME="${TEST_PROJECT_DIR}/home"
    mkdir -p "${HOME}/.claude/plugins/cache/p" "${HOME}/.claude/sessions" "${HOME}/.claude/backups" out
    touch "${HOME}/.claude/settings.json" "${HOME}/.claude/history.jsonl" "${HOME}/.claude/plugins/cache/p/plugin.json"
    vm_exec() { tar -C out -xf -; }
    sync_claude_config vm orbstack
    [ -f out/settings.json ]
    [ -f out/plugins/cache/p/plugin.json ]
    [ ! -e out/history.jsonl ]
    [ ! -e out/sessions ]
    [ ! -e out/backups ]

    command -v osascript >/dev/null || skip "needs macOS osascript"
    printf '{"installMethod":"native","hasCompletedOnboarding":true,"projects":{"/Users/me/proj":{"a":1},"/Users/me/proj/sub":{"a":2},"/Users/me/secret":{"a":3},"/workspace":{"a":4}}}' > state.json
    run _vm_claude_state state.json /Users/me/proj
    [ "$status" -eq 0 ]
    [[ "$output" == *'"installMethod": "npm"'* ]]
    [[ "$output" == *'/Users/me/proj/sub'* ]]
    [[ "$output" == *'"/workspace"'* ]]
    [[ "$output" != *'secret'* ]]
}

@test "commented-out network entries in the template are not rules" {
    "${AIBOX_BIN}" init --force >/dev/null
    [ -z "$(parse_host_services aibox.yaml)" ]
    [ -z "$(parse_network_rules aibox.yaml)" ]
    printf 'network:\n  allow:\n    - host: "api.example.com"\n      port: 443\n  host_services:\n    # - port: 1\n    - port: 5432\n' > aibox.yaml
    [ "$(parse_host_services aibox.yaml)" = "5432" ]
    [ "$(parse_network_rules aibox.yaml)" = "api.example.com:443" ]
}

@test "host service rules resolve host.internal inside the rule script" {
    # shellcheck source=../lib/network.sh
    source "${LIB_DIR}/network.sh"
    printf 'network:\n  allow_defaults: false\n  host_services:\n    - port: 5432\n' > aibox.yaml
    vm_exec() {
        shift 2
        case "$3" in
            *resolv.conf*) return 1 ;;
            *"ip route"*) echo "default via 10.1.2.1 dev eth0" ;;
            *) printf '%s\n' "$3" > rules.txt ;;
        esac
    }
    apply_network_rules vm orbstack aibox.yaml
    bash -n rules.txt
    grep -q 'getent ahostsv4 host.internal' rules.txt
    grep -q 'iptables -A OUTPUT -p tcp -d \$H4 --dport 5432 -j ACCEPT' rules.txt
    grep -q 'iptables -A OUTPUT -p tcp -d 10.1.2.1 --dport 5432 -j ACCEPT' rules.txt
}
