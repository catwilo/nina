#!/usr/bin/env bats
# devices.bats -- comportamiento de nina devices (nodes.db state model).

load helpers

setup() { setup_env; }

# _seed_self <alias> <ip> -- seed this node's own row using the real node_id.
_seed_self() {
    _nid="$(node_id)"
    {
        [ -s "$NODES_DB" ] && printf '\n'
        printf 'node_id: %s\nalias: %s\nuser: u\nport: 8022\nos: android\nkind: phone\nroot: no\nhostkey: \nip: %s\nstate: active\n' \
            "$_nid" "$1" "$2"
    } >> "$NODES_DB"
}

@test "devices list: local + active remotes, omits suspended" {
    _seed_self tx2 10.0.0.2
    _seed_node db1 10.0.0.3 active
    _seed_node tx1 10.0.0.4 suspended
    run _devices_list 0
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == tx2* ]]
    [[ "${lines[1]}" == db1* ]]
}

@test "devices list --remote-only: active remotes, no local" {
    _seed_self tx2 10.0.0.2
    _seed_node db1 10.0.0.3 active
    _seed_node tx1 10.0.0.4 suspended
    run _devices_list 1
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == db1* ]]
}

@test "devices all: every node with its state" {
    _seed_node db1 10.0.0.3 active
    _seed_node tx1 10.0.0.4 suspended
    run _devices_all
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == *active ]]
    [[ "${lines[1]}" == *suspended ]]
}

@test "devices set_state: flips state, preserves other fields" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    _devices_set_state db1 suspended suspend
    [ "$(_state_of db1)" = "suspended" ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" ip)" = "10.0.0.3" ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" user)" = "u" ]
}


@test "devices set_state: unknown alias fails without touching nodes.db" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    _before="$(cat "$NODES_DB")"
    run _devices_set_state nosuch active resume
    [ "$status" -ne 0 ]
    [ "$(cat "$NODES_DB")" = "$_before" ]
}

@test "registry_write: preserves state when the row already exists" {
    _seed_node db1 10.0.0.3 suspended
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m "seed"
    git -C "$REGISTRY_DIR" push -q origin main
    _registry_write "nid-db1" db1 u 8022 debian laptop no 10.0.0.99
    [ "$(_state_of db1)" = "suspended" ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" ip)" = "10.0.0.99" ]
}

@test "registry_nodes_update_ips: updates multiple nodes in one transaction" {
    _seed_node db1 10.0.0.3 active
    _seed_node db2 10.0.0.4 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main

    run registry_nodes_update_ips db1 10.0.0.9 db2 10.0.0.10
    [ "$status" -eq 0 ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" ip)" = "10.0.0.9" ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db2)" ip)" = "10.0.0.10" ]
    [ "$(git -C "$REGISTRY_DIR" rev-parse main)" = "$(git -C "$HOME/origin.git" rev-parse main)" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "registry_nodes_update_ips: invalid alias rolls back entire batch" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    _before="$(cat "$NODES_DB")"

    run registry_nodes_update_ips db1 10.0.0.9 missing 10.0.0.10
    [ "$status" -ne 0 ]
    [ "$(cat "$NODES_DB")" = "$_before" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}
_seed_foreign_alias() {
    printf '\nnode_id: nid-old\nalias: db1\nuser: u\nport: 8022\nos: debian\nkind: server\nroot: no\nhostkey: SHA256:oldkey\nip: 10.0.0.3\nstate: active\n' >> "$NODES_DB"
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m "seed"
    git -C "$REGISTRY_DIR" push -q origin main
}
@test "registry_write: genuine collision without consent aborts and restores main" {
    _seed_foreign_alias
    run _registry_write "nid-new" db1 u 22 debian server no 10.0.0.9
    [ "$status" -ne 0 ]
    [[ "$output" == *"not overwritten"* ]]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" node_id)" = "nid-old" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
}

@test "registry_write: genuine collision with NINA_OVERWRITE_ALIAS=yes replaces the row" {
    _seed_foreign_alias
    NINA_OVERWRITE_ALIAS=yes run _registry_write "nid-new" db1 u 22 debian server no 10.0.0.9
    [ "$status" -eq 0 ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" node_id)" = "nid-new" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
}

@test "registry_write: unchanged row restores main and drops the chore branch" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m "seed"
    git -C "$REGISTRY_DIR" push -q origin main
    run _registry_write "nid-db1" db1 u 8022 android phone no 10.0.0.3
    [ "$status" -eq 0 ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "registry_write: empty ip keeps the previous ip of the row" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m "seed"
    git -C "$REGISTRY_DIR" push -q origin main
    run _registry_write "nid-db1" db1 u 8022 android phone no
    [ "$status" -eq 0 ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" ip)" = "10.0.0.3" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "host key fingerprint: asks ssh-keyscan for ed25519 only" {
    ssh-keyscan() { printf '%s\n' "$*" > "$BATS_TEST_TMPDIR/keyscan.args"; }
    ssh-keygen() { cat > /dev/null; printf '256 SHA256:fakekey host (ED25519)\n'; }
    run _get_host_key_fingerprint 127.0.0.1 22
    [ "$status" -eq 0 ]
    [ "$output" = "SHA256:fakekey" ]
    [[ "$(cat "$BATS_TEST_TMPDIR/keyscan.args")" == *"-t ed25519"* ]]
}

@test "registry_write: keeps the previous hostkey when the scan returns nothing" {
    _nid="$(node_id)"
    printf 'node_id: %s\nalias: db2\nuser: u\nport: 8022\nos: debian\nkind: laptop\nroot: no\nhostkey: SHA256:prevkey\nip: 10.0.0.5\nstate: active\ntask_prefix: N%s\nshort_prefix: A\n' "$_nid" "$(printf '%s' "$_nid" | sha256sum | cut -c1-16)" >> "$NODES_DB"
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m "seed"
    git -C "$REGISTRY_DIR" push -q origin main
    _before="$(git -C "$REGISTRY_DIR" rev-parse HEAD)"
    _get_host_key_fingerprint() { return 0; }
    run _registry_write "$_nid" db2 u 8022 debian laptop no 10.0.0.5
    [ "$status" -eq 0 ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db2)" hostkey)" = "SHA256:prevkey" ]
    [ "$(git -C "$REGISTRY_DIR" rev-parse HEAD)" = "$_before" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
}

@test "registry_node_add: writes and publishes a new node" {
    run registry_node_add db1 10.0.0.3 u 8022
    [ "$status" -eq 0 ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" ip)" = "10.0.0.3" ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" state)" = "active" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ "$(git -C "$HOME/origin.git" rev-parse main)" = "$(git -C "$REGISTRY_DIR" rev-parse main)" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "registry_node_add: duplicate alias fails without changing the registry" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    _before="$(cat "$NODES_DB")"
    run registry_node_add db1 10.0.0.9 u 8022
    [ "$status" -ne 0 ]
    [ "$(cat "$NODES_DB")" = "$_before" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "registry_node_update: changes fields and preserves other metadata" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    run registry_node_update db1 ip 10.0.0.9 state suspended
    [ "$status" -eq 0 ]
    _row="$(blockdb_get "$NODES_DB" alias db1)"
    [ "$(blockdb_field "$_row" ip)" = "10.0.0.9" ]
    [ "$(blockdb_field "$_row" state)" = "suspended" ]
    [ "$(blockdb_field "$_row" kind)" = "phone" ]
    [ "$(git -C "$HOME/origin.git" rev-parse main)" = "$(git -C "$REGISTRY_DIR" rev-parse main)" ]
}

@test "registry_node_update: renames alias without leaving the old record" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    run registry_node_update db1 alias db2
    [ "$status" -eq 0 ]
    [ -z "$(blockdb_get "$NODES_DB" alias db1)" ]
    [ -n "$(blockdb_get "$NODES_DB" alias db2)" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
}

@test "registry_node_update: invalid state rolls back candidate and branch" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    _before="$(cat "$NODES_DB")"
    run registry_node_update db1 state invalid
    [ "$status" -ne 0 ]
    [ "$(cat "$NODES_DB")" = "$_before" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "registry_node_update: identical value does not create a commit" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    run registry_node_update db1 state active
    [ "$status" -eq 0 ]
    [ "$(blockdb_field "$(blockdb_get "$NODES_DB" alias db1)" short_prefix)" = A ]
    _before="$(git -C "$REGISTRY_DIR" rev-parse HEAD)"
    run registry_node_update db1 state active
    [ "$status" -eq 0 ]
    [ "$(git -C "$REGISTRY_DIR" rev-parse HEAD)" = "$_before" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
}

@test "registry_node_remove: removes and publishes a node" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    run registry_node_remove db1
    [ "$status" -eq 0 ]
    [ -z "$(blockdb_get "$NODES_DB" alias db1)" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ "$(git -C "$HOME/origin.git" rev-parse main)" = "$(git -C "$REGISTRY_DIR" rev-parse main)" ]
}

@test "registry transaction refuses dirty worktree without overwriting local edits" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main

    printf '\n# local uncommitted edit\n' >> "$NODES_DB"
    _before="$(cat "$NODES_DB")"

    run registry_node_update db1 ip 10.0.0.9
    [ "$status" -ne 0 ]
    [[ "$output" == *"worktree is dirty"* ]]
    [ "$(cat "$NODES_DB")" = "$_before" ]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "main" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}

@test "registry transaction refuses to run outside main" {
    _seed_node db1 10.0.0.3 active
    git -C "$REGISTRY_DIR" add nodes.db
    git -C "$REGISTRY_DIR" commit -q -m seed
    git -C "$REGISTRY_DIR" push -q origin main
    git -C "$REGISTRY_DIR" checkout -q -b local/inspection

    run registry_node_update db1 ip 10.0.0.9
    [ "$status" -ne 0 ]
    [[ "$output" == *"must be on main"* ]]
    [ "$(git -C "$REGISTRY_DIR" branch --show-current)" = "local/inspection" ]
    [ -z "$(git -C "$REGISTRY_DIR" branch --list 'chore/*')" ]
}
# End of devices tests.

@test "registry publication rejected by origin preserves the clean checkout" {
    before="$(git -C "$REGISTRY_DIR" rev-parse HEAD)"
    hook="$HOME/origin.git/hooks/pre-receive"
    printf '#!/bin/sh\nexit 1\n' > "$hook"
    chmod +x "$hook"
    run registry_node_add node 192.0.2.8 user 22
    [ "$status" -ne 0 ]
    [ "$(git -C "$REGISTRY_DIR" rev-parse HEAD)" = "$before" ]
    [ -z "$(git -C "$REGISTRY_DIR" status --porcelain)" ]
}

@test "registry reapplies its change when another writer wins the first push" {
    other="$BATS_TEST_TMPDIR/other"
    git clone -q -b main "$HOME/origin.git" "$other"
    git -C "$other" config user.email test@nina
    git -C "$other" config user.name nina-test
    _publish_interleaved() {
        marker="$BATS_TEST_TMPDIR/other-writer"
        if [ ! -f "$marker" ]; then
            (NODES_DB="$other/nodes.db"; registry_node_add first 192.0.2.3 user 22) || return 1
            : > "$marker"
        fi
        _registry_apply_add second 192.0.2.4 user 22
    }

    run _registry_transaction "test: concurrent registry writes" _publish_interleaved
    [ "$status" -eq 0 ]
    [[ "$output" == *"updated by another writer"* ]]
    [ "$(blockdb_aliases "$NODES_DB" | sort)" = $'first\nsecond' ]
    [ -z "$(git -C "$REGISTRY_DIR" status --porcelain)" ]
}

@test "status --with-id includes the verified local ID without changing peers" {
    _seed_self tx2 10.0.0.2
    _seed_node db1 10.0.0.3 active
    local expected
    expected="$(node_id)"
    NINA_STATUS_TRANSPORT=1 run _do_status --with-id
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == tx2*" node_id=$expected" ]]
    [[ "${lines[1]}" == db1* ]]
    [[ "${lines[1]}" != *node_id=* ]]

    run _do_status
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" != *node_id=* ]]
}

@test "status rejects an ID request without a local row" {
    run _do_status --remote-only --with-id
    [ "$status" -eq 2 ]
    [[ "$output" == *'--with-id requires the local row'* ]]
}

@test "create rejects duplicate IDs and aliases in the synced candidate" {
    _registry_write nid-first first u 22 debian server no
    before="$(cat "$NODES_DB")"
    run _registry_write nid-first other u 22 debian server no "" create
    [ "$status" -ne 0 ]
    run _registry_write nid-other first u 22 debian server no "" create
    [ "$status" -ne 0 ]
    [ "$(cat "$NODES_DB")" = "$before" ]
}

@test "registration replaces an alias-only row and partial upsert preserves metadata" {
    registry_node_add first 192.0.2.3 admin 22
    _registry_write nid-first first admin 22 debian server yes
    [ "$(blockdb_aliases "$NODES_DB")" = first ]
    _registry_write nid-first renamed "" "" "" "" ""
    row="$(blockdb_get "$NODES_DB" node_id nid-first)"
    [ "$(blockdb_field "$row" alias)" = renamed ]
    [ "$(blockdb_field "$row" user)" = admin ]
    [ "$(blockdb_field "$row" port)" = 22 ]
    [ "$(blockdb_field "$row" os)" = debian ]
    [ "$(blockdb_field "$row" kind)" = server ]
    [ "$(blockdb_field "$row" root)" = yes ]
    [ "$(blockdb_field "$row" ip)" = 192.0.2.3 ]
}

@test "registry rejects malformed fields and unverified alias takeover" {
    _registry_write nid-first first u 22 debian server no
    before="$(cat "$NODES_DB")"
    run registry_node_update first port 65536
    [ "$status" -ne 0 ]
    run registry_node_update first ip 100.64.256.1
    [ "$status" -ne 0 ]
    run registry_node_update first user $'u\nstate: suspended'
    [ "$status" -ne 0 ]
    run _registry_write nid-other first u 22 debian server no
    [ "$status" -ne 0 ]
    [ "$(cat "$NODES_DB")" = "$before" ]
}
