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

@test "status exposes local ID while identity alias resolves registered IDs" {
    local id
    id=$(node_id)
    printf "node_id: %s\nalias: db2\n" "$id" > "$NODES_DB"
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" status --with-id
    [ "$status" -eq 0 ]
    [[ "$output" == *"db2 "*" node_id=$id"* ]]
    run env NINA_BASE="$BASE" NODES_DB="$NODES_DB" "$NINA" identity alias "$id"
    [ "$status" -eq 0 ]
    [[ "$output" == *"db2"* ]]
}
@test "node_id rejects missing seed and preserves exact seed bytes" {
    _machine_seed() { return 1; }
    run node_id
    [ "$status" -ne 0 ]
    [ -z "$output" ]
    _machine_seed() { printf seed; }
    [ "$(node_id)" = "$(printf seed | sha256sum | cut -c1-16)" ]
}

@test "registered checksum identity is retained while new IDs require SHA-256" {
    _machine_seed() { printf seed; }
    legacy="$(printf seed | cksum | awk '{printf "%08x%08x\n",$1,$2}')"
    printf 'node_id: %s\nalias: old\n' "$legacy" > "$NODES_DB"
    [ "$(node_id)" = "$legacy" ]
    _sha256() { return 1; }
    [ "$(node_id)" = "$legacy" ]
    : > "$NODES_DB"
    run node_id
    [ "$status" -ne 0 ]
}
