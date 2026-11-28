#!/usr/bin/env bats
# keys.bats -- local SSH key lifecycle.

load helpers

setup() {
    setup_env
}

@test "local key ensure creates an unattended Ed25519 key" {
    run nina_ensure_local_key
    [ "$status" -eq 0 ]
    [ -f "$HOME/.ssh/id_ed25519" ]
    [ -f "$HOME/.ssh/id_ed25519.pub" ]
    [ "$(stat -c %a "$HOME/.ssh/id_ed25519")" = "600" ]
    [ "$(stat -c %a "$HOME/.ssh/id_ed25519.pub")" = "644" ]
    [ -n "$(ssh-keygen -lf "$HOME/.ssh/id_ed25519.pub")" ]
}

@test "local key ensure repairs a missing or stale public key from private key" {
    mkdir -p "$HOME/.ssh"
    ssh-keygen -q -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519"
    printf '%s\n' 'stale-public-key' > "$HOME/.ssh/id_ed25519.pub"

    run nina_ensure_local_key
    [ "$status" -eq 0 ]
    [ "$(cat "$HOME/.ssh/id_ed25519.pub")" = \
        "$(ssh-keygen -y -P "" -f "$HOME/.ssh/id_ed25519")" ]
}

@test "local key ensure refuses an orphan public key without overwriting it" {
    mkdir -p "$HOME/.ssh"
    printf '%s\n' 'orphan-public-key' > "$HOME/.ssh/id_ed25519.pub"

    run nina_ensure_local_key
    [ "$status" -ne 0 ]
    [[ "$output" == *"without its private key"* ]]
    [ "$(cat "$HOME/.ssh/id_ed25519.pub")" = "orphan-public-key" ]
    [ ! -f "$HOME/.ssh/id_ed25519" ]
}
