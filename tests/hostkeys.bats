#!/usr/bin/env bats
# hostkeys.bats -- discovery and explicit SSH host-key acceptance.

load helpers

setup() {
    setup_env
}

_seed_published_node() {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
}

@test "hostkey acceptance stores a fingerprint only after a matching fresh scan" {
    _seed_published_node
    HOSTKEY_SCAN='SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    _get_host_key_fingerprint() {
        [ "$NODES_DB" != "$REGISTRY_DIR/nodes.db" ] || return 91
        [ "$(git -C "$REGISTRY_DIR" branch --show-current)" != main ] || return 92
        : > "$BATS_TEST_TMPDIR/scan-ran-inside-transaction"
        printf '%s\n' "$HOSTKEY_SCAN"
    }

    run _devices_hostkey_accept db1 "$HOSTKEY_SCAN"
    [ "$status" -eq 0 ]
    [ -f "$BATS_TEST_TMPDIR/scan-ran-inside-transaction" ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" hostkey)" = "$HOSTKEY_SCAN" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = main ]
    [ "$(git -C "$REGISTRY_DIR" rev-parse main)" = "$(git -C "$HOME/origin.git" rev-parse main)" ]
}

@test "hostkey acceptance rejects a mismatch without changing trusted registry data" {
    _seed_published_node
    _before="$(cat "$NODES_DB")"
    HOSTKEY_SCAN='SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    _get_host_key_fingerprint() {
        printf '%s\n' "$HOSTKEY_SCAN"
    }
    _expected='SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB'

    run _devices_hostkey_accept db1 "$_expected"
    [ "$status" -ne 0 ]
    [[ "$output" == *"fingerprint mismatch"* ]]
    [ "$(cat "$NODES_DB")" = "$_before" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = main ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "hostkey acceptance rejects an invalid fingerprint before scanning" {
    _seed_published_node
    _get_host_key_fingerprint() {
        : > "$BATS_TEST_TMPDIR/hostkey-scan-called"
        printf '%s\n' 'invalid'
    }

    run _devices_hostkey_accept db1 'SHA256:invalid'
    [ "$status" -ne 0 ]
    [ ! -f "$BATS_TEST_TMPDIR/hostkey-scan-called" ]
    [ -z "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" hostkey)" ]
}
