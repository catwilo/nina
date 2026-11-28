#!/usr/bin/env bats
# identity_uuid.bats -- POSIX UUID fallback.

load helpers

setup() {
    setup_env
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
