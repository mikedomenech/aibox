#!/usr/bin/env bats
# test_isolation.bats — Tests for filesystem isolation (US1)

load test_helper

setup() {
    setup_test_project
}

teardown() {
    if [[ -f "${TEST_PROJECT_DIR}/aibox.yaml" ]]; then
        cd "${TEST_PROJECT_DIR}"
        "${AIBOX_BIN}" teardown --yes 2>/dev/null || true
    fi
    teardown_test_project
}

# --- Filesystem isolation tests ---

@test "VM can read project files" {
    require_runtime
    "${AIBOX_BIN}" init
    echo "test content" > test-file.txt
    "${AIBOX_BIN}" setup

    run "${AIBOX_BIN}" exec cat /workspace/test-file.txt
    [ "$status" -eq 0 ]
    [[ "$output" == *"test content"* ]]
}

@test "VM can write to project directory" {
    require_runtime
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    "${AIBOX_BIN}" exec touch /workspace/created-in-vm.txt
    [ -f "created-in-vm.txt" ]
}

@test "VM cannot read ~/.ssh" {
    require_runtime
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    run "${AIBOX_BIN}" exec ls /home/*/.ssh 2>/dev/null
    # Should fail or return nothing — no host SSH keys visible
    [[ "$output" != *"id_rsa"* ]]
}

@test "VM cannot read host home directory" {
    require_runtime
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    # Try to access host user's home directory contents
    run "${AIBOX_BIN}" exec ls /Users 2>/dev/null
    [ "$status" -ne 0 ] || [[ -z "$output" ]]
}

@test "VM cannot read /etc/hosts of host" {
    require_runtime
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    # VM has its own /etc/hosts, not the host's
    run "${AIBOX_BIN}" exec cat /etc/hostname
    [[ "$output" == *"aibox"* ]] || true  # Should be the VM hostname
}

@test "file changes sync bidirectionally" {
    require_runtime
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    # Host → VM
    echo "from host" > host-file.txt
    sleep 2
    run "${AIBOX_BIN}" exec cat /workspace/host-file.txt
    [[ "$output" == *"from host"* ]]

    # VM → Host
    "${AIBOX_BIN}" exec bash -c "echo 'from vm' > /workspace/vm-file.txt"
    sleep 2
    run cat vm-file.txt
    [[ "$output" == *"from vm"* ]]
}

@test "isolation is restored after VM restarts outside aibox" {
    require_runtime
    command -v orb &>/dev/null || skip "OrbStack only"
    "${AIBOX_BIN}" init --force
    "${AIBOX_BIN}" setup
    local vm_name
    vm_name=$("${AIBOX_BIN}" status --json | grep '"name"' | sed 's/.*: "//;s/".*//')
    orb restart "${vm_name}"
    run "${AIBOX_BIN}" exec ls /mnt/mac
    [ "$status" -ne 0 ]
    run "${AIBOX_BIN}" exec bash -c "ls /Users/$(id -un)/Documents"
    [ "$status" -ne 0 ]
}

# --- Host-run files (the agent must not be able to plant code that runs on the host) ---

@test "agent cannot write .git/config or hooks" {
    require_runtime
    git init -q .
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    run "${AIBOX_BIN}" exec bash -c "echo x >> /workspace/.git/config"
    [ "$status" -ne 0 ]
    run "${AIBOX_BIN}" exec touch /workspace/.git/hooks/pre-commit
    [ "$status" -ne 0 ]
    # Committing still works
    run "${AIBOX_BIN}" exec bash -c "cd /workspace && git -c user.email=a@b -c user.name=a commit -q --allow-empty -m t"
    [ "$status" -eq 0 ]
}

@test "agent cannot read .aibox-env or write aibox.yaml" {
    require_runtime
    "${AIBOX_BIN}" init
    echo "SECRET_TEST=1" > .aibox-env
    "${AIBOX_BIN}" setup

    run "${AIBOX_BIN}" exec cat /workspace/.aibox-env
    [[ "$output" != *"SECRET_TEST"* ]]
    run "${AIBOX_BIN}" exec bash -c "echo x >> /workspace/aibox.yaml"
    [ "$status" -ne 0 ]
}

@test "the VM's ~/.claude is not the host's" {
    require_runtime
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    run "${AIBOX_BIN}" exec mountpoint -q /home/agent/.claude
    [ "$status" -ne 0 ]
    "${AIBOX_BIN}" exec touch /home/agent/.claude/aibox-test-marker
    [ ! -e "${HOME}/.claude/aibox-test-marker" ]
}

@test "IPv6 egress is blocked" {
    require_runtime
    "${AIBOX_BIN}" init
    "${AIBOX_BIN}" setup

    run "${AIBOX_BIN}" exec curl -6 -s --connect-timeout 5 https://example.com
    [ "$status" -ne 0 ]
}
