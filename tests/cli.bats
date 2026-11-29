#!/usr/bin/env bats
# cli.bats -- public executable and central loader integration.

load helpers

setup() {
    setup_env
    ln -s "$REPO/lib" "$BASE/lib"
    ln -s "$REPO/readme.txt" "$BASE/readme.txt"
}

@test "public executable loads central modules and displays top-level help" {
    run env NOEMAP_DATA="$BASE" NODES_DB="$NODES_DB" "$NINA" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"nina ssh-setup <alias>"* ]]
    [[ "$output" == *"hostkey-accept"* ]]
}

@test "public executable dispatches devices help through the normal lock path" {
    run env NOEMAP_DATA="$BASE" NODES_DB="$NODES_DB" "$NINA" devices --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"hostkey-refresh"* ]]
    [[ "$output" == *"hostkey-accept"* ]]
}
@test "public devices command defaults to list when no subcommand is given" {
    _nid="$(node_id)"
    {
        printf 'node_id: %s\n' "$_nid"
        printf '%s\n' \
            'alias: db2' \
            'user: u' \
            'port: 22' \
            'os: debian' \
            'kind: laptop' \
            'root: no' \
            'hostkey:' \
            'ip: 127.0.0.1' \
            'state: active'
    } >> "$NODES_DB"

    run env NOEMAP_DATA="$BASE" NODES_DB="$NODES_DB" "$NINA" devices
    [ "$status" -eq 0 ]
    [[ "$output" == *"db2 127.0.0.1 u 22 computador debian"* ]]
    [[ "$output" != *"can't shift"* ]]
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
    run env NOEMAP_DATA="$BASE" NODES_DB="$NODES_DB" "$NINA" status -h
    [ "$status" -eq 0 ]
    [[ "$output" == *"usage: nina status"* ]]
    [[ "$output" == *"--remote-only"* ]]
}

@test "public executable rejects unknown top-level commands" {
    run env NOEMAP_DATA="$BASE" NODES_DB="$NODES_DB" "$NINA" invalid-command
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: nina <subcommand>"* ]]
}

@test "NINA_BASE selects an alternate data root when NOEMAP_DATA is absent" {
    _custom="$HOME/custom-nina"
    mkdir -p "$_custom"
    ln -s "$REPO/lib" "$_custom/lib"
    printf '%s\n' 'CUSTOM_NINA_BASE_MARKER' > "$_custom/readme.txt"

    run env -u NOEMAP_DATA -u NOEMAP_BASE \
        NINA_BASE="$_custom" NODES_DB="$NODES_DB" "$NINA" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"CUSTOM_NINA_BASE_MARKER"* ]]
}

@test "NOEMAP_DATA takes precedence over NINA_BASE" {
    _custom="$HOME/custom-nina"
    mkdir -p "$_custom"
    ln -s "$REPO/lib" "$_custom/lib"
    printf '%s\n' 'WRONG_DATA_ROOT_MARKER' > "$_custom/readme.txt"

    run env NOEMAP_DATA="$BASE" NINA_BASE="$_custom" \
        NODES_DB="$NODES_DB" "$NINA" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"TOP-LEVEL COMMANDS"* ]]
    [[ "$output" != *"WRONG_DATA_ROOT_MARKER"* ]]
}

@test "public ssh-setup dispatch releases its lock after an unknown alias" {
    run env NOEMAP_DATA="$BASE" NODES_DB="$NODES_DB" "$NINA" ssh-setup missing
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown node alias"* ]]
    [ ! -f "$HOME/.ssh/id_ed25519" ]
    [ -z "$(find "$BASE" -type f -name '*.lock' -print -quit)" ]
}
