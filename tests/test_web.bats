#!/usr/bin/env bats
# test_web.bats — network.allow_web rule generation (no VM required)

load test_helper

setup() {
    setup_test_project
    LIB_DIR="${AIBOX_DIR}/lib"
    source "${LIB_DIR}/common.sh"
    source "${LIB_DIR}/network.sh"
}

teardown() {
    teardown_test_project
}

@test "allow_web defaults to off" {
    printf 'network:\n  allow_defaults: true\n' > aibox.yaml
    run web_allow_rules aibox.yaml
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "allow_web: true opens ports 80 and 443 to any host" {
    printf 'network:\n  allow_defaults: true\n  allow_web: true\n' > aibox.yaml
    run web_allow_rules aibox.yaml
    [ "$status" -eq 0 ]
    [[ "$output" == *"-p tcp --dport 80 -j ACCEPT"* ]]
    [[ "$output" == *"-p tcp --dport 443 -j ACCEPT"* ]]
    [[ "$output" != *" -d "* ]]
}

@test "allow_web rules can target ip6tables" {
    printf 'network:\n  allow_web: true\n' > aibox.yaml
    run web_allow_rules aibox.yaml ip6tables
    [[ "$output" == *"sudo ip6tables -A OUTPUT -p tcp --dport 443 -j ACCEPT"* ]]
}
