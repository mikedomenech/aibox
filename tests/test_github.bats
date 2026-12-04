#!/usr/bin/env bats
# test_github.bats — GitHub token selection (no VM required)

load test_helper

setup() {
    setup_test_project
    LIB_DIR="${AIBOX_DIR}/lib"
    # shellcheck source=../lib/common.sh
    source "${LIB_DIR}/common.sh"
    # shellcheck source=../lib/github.sh
    source "${LIB_DIR}/github.sh"
    unset GH_TOKEN GITHUB_TOKEN
    # Fake gh on PATH so tests never touch the real host login
    mkdir -p "${TEST_PROJECT_DIR}/fakebin"
    printf '#!/bin/sh\necho host-token\n' > "${TEST_PROJECT_DIR}/fakebin/gh"
    chmod +x "${TEST_PROJECT_DIR}/fakebin/gh"
    PATH="${TEST_PROJECT_DIR}/fakebin:${PATH}"
}

teardown() {
    teardown_test_project
}

@test "use_host_token defaults to off" {
    printf 'resources:\n  cpu: 2\n' > aibox.yaml
    run github_use_host_token aibox.yaml
    [ "$status" -ne 0 ]
}

@test "use_host_token: true uses the host gh token" {
    printf 'github:\n  use_host_token: true\n' > aibox.yaml
    printf 'GH_TOKEN=file-token\n' > .aibox-env
    run github_effective_token aibox.yaml
    [ "$output" = "host-token" ]
}

@test "GH_TOKEN from .aibox-env is used by default" {
    printf 'resources:\n  cpu: 2\n' > aibox.yaml
    printf '# comment\nGH_TOKEN=file-token\n' > .aibox-env
    run github_effective_token aibox.yaml
    [ "$output" = "file-token" ]
}

@test "pass-through GH_TOKEN is used when no env file token" {
    printf 'env:\n  pass_through:\n    - GH_TOKEN\n' > aibox.yaml
    GH_TOKEN=env-token run github_effective_token aibox.yaml
    [ "$output" = "env-token" ]
}

@test "no token configured gives empty output and no error" {
    printf 'resources:\n  cpu: 2\n' > aibox.yaml
    run github_effective_token aibox.yaml
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "aibox source does not hardcode the current user's name" {
    run grep -rnF "$(id -un)" "${AIBOX_DIR}/lib" "${AIBOX_DIR}/bin" "${AIBOX_DIR}/templates"
    [ "$status" -ne 0 ]
}
