#!/usr/bin/env bats
# node_alias.bats -- alias resolution with registry and offline cache fallback.

load helpers

setup() { setup_env; }

_seed_self() {
    _nid="$(node_id)"
    {
        [ -s "$NODES_DB" ] && printf '\n'
        printf 'node_id: %s\nalias: %s\nuser: u\nport: 8022\nos: android\nkind: phone\nroot: no\nhostkey: \nip: %s\nstate: active\n' \
            "$_nid" "$1" "$2"
    } >> "$NODES_DB"
}

@test "node_alias: registry row present returns registry alias" {
    _seed_self tx2 10.0.0.2
    [ "$(node_alias)" = "tx2" ]
}

@test "node_alias: registry empty falls back to node-config cache" {
    : > "$NODES_DB"
    printf 'tx2|u|8022|android|phone|no\n' > "$NODE_CONFIG"
    [ "$(node_alias)" = "tx2" ]
}

@test "node_alias: no registry row and no cache returns empty" {
    : > "$NODES_DB"
    rm -f "$NODE_CONFIG"
    [ -z "$(node_alias)" ]
}

@test "node_alias: registry row wins over cache on conflict" {
    _seed_self tx2 10.0.0.2
    printf 'WRONG|u|8022|android|phone|no\n' > "$NODE_CONFIG"
    [ "$(node_alias)" = "tx2" ]
}

@test "node_alias: cache in nina/state found when BASE override absent" {
    unset BASE
    NODE_CONFIG="$HOME/.local/share/nina/state/node-config"
    mkdir -p "$(dirname "$NODE_CONFIG")"
    printf 'tx2|u|8022|android|phone|no\n' > "$NODE_CONFIG"
    [ "$(node_alias)" = "tx2" ]
}
@test "node_alias_set: writes the local node-config cache" {
    unset BASE
    export NODE_CONFIG="$HOME/.local/share/nina/state/node-config"
    rm -f "$NODE_CONFIG"
    node_alias_set tx2 u 8022 android phone no >/dev/null 2>&1
    [ -f "$NODE_CONFIG" ]
    [ "$(cat "$NODE_CONFIG")" = "tx2|u|8022|android|phone|no" ]
}

@test "node registration assigns stable task prefix and exposes it through Nina" {
    _nid="$(node_id)"
    _registry_write "$_nid" db2 u 22 debian laptop no 127.0.0.1
    _row="$(blockdb_get "$NODES_DB" node_id "$_nid")"
    _prefix="$(blockdb_field "$_row" task_prefix)"
    [[ "$_prefix" =~ ^N[0-9a-f]{16}$ ]]
    [ "$(nina_node_prefix_ensure)" = "$_prefix" ]
    _registry_write "$_nid" db2 u 22 debian laptop no 127.0.0.1
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" node_id "$_nid")" task_prefix)" = "$_prefix" ]
}

@test "short node letters are stable and allocated in order" {
    _nid="$(node_id)"
    _registry_write "$_nid" db2 u 22 debian laptop no 127.0.0.1
    [ "$(nina_node_letter_ensure)" = A ]
    _registry_write other-node db3 u 22 debian laptop no 127.0.0.2
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" node_id other-node)" short_prefix)" = B ]
    _registry_write "$_nid" db2 u 22 debian laptop no 127.0.0.1
    [ "$(nina_node_letter_ensure)" = A ]
}

@test "short node letter change rejects a letter owned by another node" {
    _nid="$(node_id)"
    _registry_write "$_nid" db2 u 22 debian laptop no 127.0.0.1
    _registry_write other-node db3 u 22 debian laptop no 127.0.0.2
    ! _registry_apply_letter B
    nina_node_letter_set C
    [ "$(nina_node_letter_ensure)" = C ]
}

@test "registry backfill assigns every node including suspended nodes" {
    cat > "$NODES_DB" <<'DB'
node_id: old
alias: tx1
state: suspended

node_id: middle
alias: db1
state: active
short_prefix: C

node_id: local
alias: tx2
state: active
DB
    _registry_backfill_letters
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" node_id old)" short_prefix)" = A ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" node_id middle)" short_prefix)" = C ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" node_id local)" short_prefix)" = B ]
}

@test "registry backfill rejects duplicate letters" {
    cat > "$NODES_DB" <<'DB'
node_id: first
short_prefix: A

node_id: second
short_prefix: A
DB
    ! _registry_backfill_letters
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" node_id second)" short_prefix)" = A ]
}

@test "historical db1 C is preserved while all nodes receive letters" {
    cat > "$NODES_DB" <<'DB'
node_id: tx1-id
alias: tx1
state: suspended

node_id: db1-id
alias: db1
state: active

node_id: db2-id
alias: db2
state: active

node_id: tx2-id
alias: tx2
state: active
DB
    _registry_apply_letter C db1
    _registry_backfill_letters
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias tx1)" short_prefix)" = A ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" short_prefix)" = C ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db2)" short_prefix)" = B ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias tx2)" short_prefix)" = D ]
}
@test "unknown remote ID never resolves to the local cached alias" {
    printf 'tx2|u|8022|android|phone|no\n' > "$NODE_CONFIG"
    [ -z "$(node_alias unknown)" ]
    [ "$(node_alias "$(node_id)")" = tx2 ]
}

@test "self-registration failure prevents full SSH setup" {
    . "$LIB_NINA/identity/self_register.sh"
    . "$LIB_NINA/commands/discovery.sh"
    _registry_sync_local() { return 0; }
    printf 'tx2|u|8022|android|phone|no\n' > "$NODE_CONFIG"
    detect_tailscale_ip() { printf '100.64.0.2\n'; }
    node_alias_set() { return 1; }
    ssh_key_bootstrap() { printf 'unexpected SSH setup\n'; }
    run _do_all
    [ "$status" -ne 0 ]
    [[ "$output" != *"unexpected SSH setup"* ]]
}

@test "Tailscale fallback ignores non-VPN and out-of-range addresses" {
    command() {
        if [ "$1" = -v ] && [ "$2" = tailscale ]; then return 1; fi
        builtin command "$@"
    }
    detect_os() { printf android; }
    ifconfig() {
        printf 'wlan0: flags\n    inet 100.80.0.1\ntun0: flags\n    inet 100.32.0.1\ntun1: flags\n    inet 100.64.0.2\n'
    }
    [ "$(detect_tailscale_ip)" = 100.64.0.2 ]
    ifconfig() {
        printf 'tun0: flags\n    inet 100.65.0.1\ntun1: flags\n    inet 100.64.0.2\n'
    }
    run detect_tailscale_ip
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}
