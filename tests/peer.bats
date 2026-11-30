#!/usr/bin/env bats
# peer.bats -- single-peer SSH setup.

load helpers

setup() {
    setup_env
}

@test "ssh-setup rejects an unknown alias" {
    run _do_ssh_setup missing
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown node alias"* ]]
    [ ! -f "$HOME/.ssh/id_ed25519" ]
}

@test "ssh-setup installs the local key through stdin and verifies SSH" {
    _seed_node db1 10.0.0.3 active

    has_cmd() {
        [ "$1" = ssh-copy-id ] && return 1
        command -v "$1" >/dev/null 2>&1
    }
    ssh() {
        case " $* " in
            *"BatchMode=yes"*) return 0 ;;
            *) cat > "$BATS_TEST_TMPDIR/remote-key-input"; return 0 ;;
        esac
    }

    run _do_ssh_setup db1 </dev/null
    [ "$status" -eq 0 ]
    [ -s "$HOME/.ssh/id_ed25519" ]
    [ -s "$HOME/.ssh/id_ed25519.pub" ]
    [ "$(cat "$BATS_TEST_TMPDIR/remote-key-input")" = \
        "$(cat "$HOME/.ssh/id_ed25519.pub")" ]
    [[ "$output" == *"key auth verified"* ]]
}

@test "ssh-setup limits SSH to the Nina key and skips broken system config" {
    _seed_node db1 10.0.0.3 active

    ssh-copy-id() {
        [[ " $* " == *" -F /dev/null "* ]]
        [[ " $* " == *" -o IdentitiesOnly=yes "* ]]
        [[ " $* " == *" -o IdentityFile=$HOME/.ssh/id_ed25519 "* ]]
        return 0
    }
    ssh() {
        [[ " $* " == *" -F /dev/null "* ]]
        [[ " $* " == *" -i $HOME/.ssh/id_ed25519 "* ]]
        [[ " $* " == *" IdentitiesOnly=yes "* ]]
    }

    run _do_ssh_setup db1 </dev/null
    [ "$status" -eq 0 ]
    [[ "$output" == *"key auth verified"* ]]
}

@test "ssh-setup rejects a node without IP or user" {
    printf '\nalias: db1\nuser: u\nport: 8022\nip: \nstate: active\n' >> "$NODES_DB"

    run _do_ssh_setup db1
    [ "$status" -ne 0 ]
    [[ "$output" == *"requires an IP address and SSH user"* ]]
    [ ! -f "$HOME/.ssh/id_ed25519" ]
}
