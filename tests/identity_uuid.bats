#!/usr/bin/env bats
# identity_uuid.bats -- POSIX UUID fallback.

load helpers

setup() {
    setup_env
    ln -s "$REPO/lib" "$BASE/lib"
}

@test "urandom UUID fallback emits a valid UUID v4" {
    run _gen_uuid_from_urandom
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$ ]]
}
@test "urandom UUID fallback generates distinct identifiers" {
    _uuid_first="$(_gen_uuid_from_urandom)"
    _uuid_second="$(_gen_uuid_from_urandom)"
    [ -n "$_uuid_first" ]
    [ -n "$_uuid_second" ]
    [ "$_uuid_first" != "$_uuid_second" ]
}

@test "identity show and alias expose the registered Nina identity" {
    local id
    id=$(node_id)
    printf "node_id: %s\nalias: db2\n" "$id" > "$NODES_DB"
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" identity show
    [ "$status" -eq 0 ]
    [[ "$output" == *"$id db2"* ]]
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" identity alias "$id"
    [ "$status" -eq 0 ]
    [[ "$output" == *"db2"* ]]
}
