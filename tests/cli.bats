#!/usr/bin/env bats
# cli.bats -- public executable and central loader integration.

load helpers

setup() {
    setup_env
    ln -s "$REPO/lib" "$BASE/lib"
    ln -s "$REPO/readme.txt" "$BASE/readme.txt"
}

@test "public executable loads central modules and displays top-level help" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"nina ssh-setup [alias]"* ]]
    [[ "$output" == *"USO DIARIO"* ]]
    [[ "$output" == *"CONFIGURACIÓN"* ]]
    [[ "$output" == *"GESTIÓN"* ]]
    [[ "$output" == *"nina devices --help"* ]]
    [[ "$output" != *"nina identity letter"* ]]
    [[ "$output" != *"nina identity prefix"* ]]
    [[ "$output" != *"nina identity show"* ]]
    [[ "$output" == *"no toca claves"* ]]
    [[ "${output##*USO DIARIO}" == *"nina status"* ]]
    [[ "$output" != *$'\e['* ]]
    [[ "$output" != *"nina all"* ]]
    [[ "$output" != *"nina devices list"* ]]
}

@test "public devices help works without taking the writer lock" {
    mkdir -p "$BASE/tmp/nina.lock"
    printf '%s\n' "$$" > "$BASE/tmp/nina.lock/pid"
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" devices --help
    [ "$(cat "$BASE/tmp/nina.lock/pid")" = "$$" ]
    [ "$status" -eq 0 ]
    [[ "$output" == *"hostkey-refresh"* ]]
    [[ "$output" == *"hostkey-accept"* ]]
    [[ "$output" == *"nina devices set-local"* ]]
    [[ "$output" == *"nina devices create"* ]]
    [[ "$output" == *"nina devices upsert"* ]]
}
@test "renamed identity device actions dispatch" {
    for action in set-local create upsert; do
        run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" devices "$action"
        [ "$status" -ne 0 ]
        [[ "$output" == *"usage: nina devices $action"* ]]
    done
}

@test "obsolete device identity names are rejected" {
    for old in node-set node-add registry-set; do
        run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" devices "$old"
        [ "$status" -ne 0 ]
        [[ "$output" == *"unknown devices subcommand"* ]]
    done
}

@test "devices without an action shows management help" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" devices
    [ "$status" -eq 0 ]
    [[ "$output" == *"nina devices add"* ]]
    [[ "$output" == *"usa nina status"* ]]
}

@test "duplicate command names are rejected" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" all
    [ "$status" -ne 0 ]
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" default
    [ "$status" -ne 0 ]
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" devices list
    [ "$status" -ne 0 ]
}

@test "ssh-setup without alias handles all peers; alias targets one peer" {
    . "$LIB_NINA/core/dispatch.sh"
    _dispatch_lock_wrap() { return 0; }
    ssh_key_bootstrap() { printf 'all-peers\n'; }
    _do_ssh_setup() { printf 'peer:%s\n' "$1"; }

    run nina_dispatch ssh-setup
    [ "$status" -eq 0 ]
    [[ "$output" == *'all-peers'* ]]
    run nina_dispatch ssh-setup db2
    [ "$status" -eq 0 ]
    [[ "$output" == *'peer:db2'* ]]
    run nina_dispatch ssh-setup db2 tx2
    [ "$status" -eq 2 ]
}

@test "identity show is replaced by status --with-id" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" identity show
    [ "$status" -ne 0 ]
}

@test "bootstrap-keys is no longer a public command" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" bootstrap-keys
    [ "$status" -ne 0 ]
}

@test "top-level dispatcher defaults to all when no arguments are given" {
    . "$LIB_NINA/core/dispatch.sh"
    _dispatch_lock_wrap() { return 0; }
    _do_all() { printf '%s\n' 'all-dispatched'; }

    run nina_dispatch
    [ "$status" -eq 0 ]
    [[ "$output" == *"all-dispatched"* ]]
}

@test "public executable dispatches status help without registry access" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" status -h
    [ "$status" -eq 0 ]
    [[ "$output" == *"usage: nina status"* ]]
    [[ "$output" == *"--remote-only"* ]]
}

@test "public executable rejects unknown top-level commands" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" invalid-command
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: nina <subcommand>"* ]]
}

@test "NINA_BASE selects an alternate data root" {
    _custom="$HOME/custom-nina"
    mkdir -p "$_custom"
    ln -s "$REPO/lib" "$_custom/lib"
    printf '%s\n' 'CUSTOM_NINA_BASE_MARKER' > "$_custom/readme.txt"

    run env NINA_BASE="$_custom" NODES_DB="$NODES_DB" "$NINA" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"CUSTOM_NINA_BASE_MARKER"* ]]
}

@test "public ssh-setup dispatch releases its lock after an unknown alias" {
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" ssh-setup missing
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown node alias"* ]]
    [ ! -f "$HOME/.ssh/id_ed25519" ]
    [ ! -d "$BASE/tmp/nina.lock" ]
}

@test "lock contender cannot remove the live owner's lock" {
    mkdir -p "$BASE/tmp/nina.lock"
    printf '%s\n' "$$" > "$BASE/tmp/nina.lock/pid"
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" self-register
    [ "$status" -ne 0 ]
    [[ "$output" == *"nina is already running"* ]]
    [ "$(cat "$BASE/tmp/nina.lock/pid")" = "$$" ]
}
