#!/usr/bin/env bats
load helpers

setup() {
    setup_env
    export SYNC_CORE_DIR="$BATS_TEST_DIRNAME/../../sync-core"
    . "$LIB_NINA/connection/registry_distribution.sh"
    _seed_node alpha 192.0.2.1 active
    _seed_node beta 192.0.2.2 active
    _seed_node paused 192.0.2.3 suspended
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -m seed
    git -C "$REGISTRY_DIR" push origin main
}

@test "distribution rejects missing JSON from nya" {
    nya() { return 2; }
    run _distribute_registry
    [ "$status" -eq 1 ]
    [[ "$output" == *"invalid or missing distribution results"* ]]
}

@test "distribution reports missing and failed nodes from a fixed active snapshot" {
    nya() {
        [[ "$NINA_NYA_TARGETS" == *alpha* && "$NINA_NYA_TARGETS" == *beta* ]]
        [[ "$NINA_NYA_TARGETS" != *paused* ]]
        printf '%s\n' '{"workers":[{"alias":"alpha","exit":255}]}'
        return 1
    }
    run _distribute_registry
    [ "$status" -eq 1 ]
    [[ "$output" == *"registry pending on: alpha beta"* ]]
}

@test "distribution confirms success only when every active peer succeeded" {
    nya() { printf '%s\n' '{"workers":[{"alias":"alpha","exit":0},{"alias":"beta","exit":0}]}'; }
    run _distribute_registry
    [ "$status" -eq 0 ]
    [[ "$output" == *"registry distributed to every active peer"* ]]
}

@test "distribution rejects origin advancing during delivery" {
    nya() {
        git -C "$REGISTRY_DIR" commit --allow-empty -m concurrent >&2
        git -C "$REGISTRY_DIR" push origin main >&2
        printf '%s\n' '{"workers":[{"alias":"alpha","exit":0},{"alias":"beta","exit":0}]}'
    }
    run _distribute_registry
    [ "$status" -eq 1 ]
    [[ "$output" == *"registry changed during distribution"* ]]
}
