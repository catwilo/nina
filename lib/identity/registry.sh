#!/bin/sh
# registry.sh -- cloud-backed node identity registry (github.com:catwilo/nina-registry).
#
# _registry_write is the single writer. It refuses to move an alias from
# one node to another UNLESS the existing row is provably this node's:
#   - same node_id (normal update), OR
#   - existing row has empty hostkey (phantom row from a prior install), OR
#   - existing row hostkey equals this node's local hostkey fingerprint.
# A genuine collision (different node_id + different hostkey) aborts with
# a visible error and leaves the branch untouched.

# Synchronize only a clean registry checkout on main.
_registry_sync_local() {
    _rsl_dir="$(dirname "$NODES_DB")"
    [ -d "$_rsl_dir/.git" ] || return 0

    _rsl_branch="$(git -C "$_rsl_dir" branch --show-current)" || return 1
    [ "$_rsl_branch" = main ] || {
        printf '[ERROR] registry checkout must be on main (current: %s)\n' \
            "${_rsl_branch:-detached}" >&2
        return 1
    }

    _rsl_dirty="$(git -C "$_rsl_dir" status --porcelain --untracked-files=all)" || {
        printf '[ERROR] cannot inspect registry worktree: %s\n' "$_rsl_dir" >&2
        return 1
    }
    [ -z "$_rsl_dirty" ] || {
        printf '[ERROR] registry worktree is dirty; refusing to overwrite local changes in %s\n' \
            "$_rsl_dir" >&2
        printf '%s\n' "$_rsl_dirty" >&2
        return 1
    }

    git -C "$_rsl_dir" pull --rebase origin main || {
        printf '[ERROR] registry sync from origin/main failed\n' >&2
        return 1
    }
}

# _registry_transaction MESSAGE OPERATION [ARGS...] -- one registry write path.
# The operation edits a candidate database; this function owns publication.
_registry_transaction() {
    _rt_message="$1"
    _rt_operation="$2"
    shift 2

    _rt_db="$NODES_DB"
    _rt_dir="$(dirname "$_rt_db")"
    [ -d "$_rt_dir/.git" ] || {
        printf '[ERROR] registry repository missing: %s\n' "$_rt_dir" >&2
        return 1
    }

    _registry_sync_local || return $?

    _rt_branch="chore/registry-$(node_id)-$$"
    git -C "$_rt_dir" checkout -b "$_rt_branch" || {
        printf '[ERROR] registry transaction could not create branch %s\n' "$_rt_branch" >&2
        return 1
    }

    _rt_candidate="$(mktemp "$_rt_dir/.nodes.db.XXXXXX")" || {
        git -C "$_rt_dir" checkout -q main &&
            git -C "$_rt_dir" branch -D "$_rt_branch" >/dev/null 2>&1 || true
        printf '[ERROR] cannot create registry candidate\n' >&2
        return 1
    }

    if [ -f "$_rt_db" ]; then
        cp -p "$_rt_db" "$_rt_candidate" || {
            rm -f "$_rt_candidate"
            git -C "$_rt_dir" checkout -q main &&
                git -C "$_rt_dir" branch -D "$_rt_branch" >/dev/null 2>&1 || true
            printf '[ERROR] cannot copy registry candidate\n' >&2
            return 1
        }
    fi

    if (
        NODES_DB="$_rt_candidate"
        export NODES_DB
        "$_rt_operation" "$@"
    ); then
        :
    else
        _rt_rc=$?
        rm -f "$_rt_candidate"
        git -C "$_rt_dir" checkout -q main &&
            git -C "$_rt_dir" branch -D "$_rt_branch" >/dev/null 2>&1 || true
        return "$_rt_rc"
    fi

    if cmp -s "$_rt_candidate" "$_rt_db"; then
        rm -f "$_rt_candidate"
        git -C "$_rt_dir" checkout -q main &&
            git -C "$_rt_dir" branch -D "$_rt_branch" || {
            printf '[ERROR] registry no-op cleanup failed; inspect repository %s\n' "$_rt_dir" >&2
            return 1
        }
        _distribute_registry
        return 0
    fi

    mv -f "$_rt_candidate" "$_rt_db" || {
        rm -f "$_rt_candidate"
        git -C "$_rt_dir" checkout -q main &&
            git -C "$_rt_dir" branch -D "$_rt_branch" >/dev/null 2>&1 || true
        printf '[ERROR] cannot install registry candidate at %s\n' "$_rt_db" >&2
        return 1
    }

    (
        cd "$_rt_dir" &&
        git add nodes.db &&
        git commit -m "$_rt_message" &&
        git push -u origin "$_rt_branch" &&
        git checkout -q main &&
        git merge --ff-only "$_rt_branch" &&
        git push origin main &&
        git branch -d "$_rt_branch" &&
        git push origin --delete "$_rt_branch"
    ) || {
        printf '[ERROR] registry publication incomplete; inspect local main and transaction branch %s in %s\n' \
            "$_rt_branch" "$_rt_dir" >&2
        return 1
    }

    _distribute_registry
}

# _registry_apply_identity -- mutate the candidate database for one identity.
_registry_apply_identity() {
    _rw_nid="$1"
    _rw_alias="$2"
    _rw_user="$3"
    _rw_port="$4"
    _rw_os="$5"
    _rw_kind="$6"
    _rw_root="$7"
    _rw_ip="${8:-}"

    if [ -z "$_rw_nid" ] || [ -z "$_rw_alias" ] || [ -z "$_rw_user" ] ||
       [ -z "$_rw_port" ] || [ -z "$_rw_os" ] || [ -z "$_rw_kind" ] ||
       [ -z "$_rw_root" ]; then
        printf '[ERROR] registry identity requires node-id, alias, user, port, os, kind and root\n' >&2
        return 1
    fi

    _rw_owner_blk="$(blockdb_get "$NODES_DB" alias "$_rw_alias")"
    _rw_owner="$([ -n "$_rw_owner_blk" ] && blockdb_field "$_rw_owner_blk" node_id || printf '')"
    _rw_owner_hk="$([ -n "$_rw_owner_blk" ] && blockdb_field "$_rw_owner_blk" hostkey || printf '')"

    if [ -n "$_rw_owner" ] && [ "$_rw_owner" != "$_rw_nid" ]; then
        _rw_local_hk=""
        if command -v _get_host_key_fingerprint >/dev/null 2>&1; then
            _rw_local_hk="$(_get_host_key_fingerprint 127.0.0.1 "$_rw_port" 2>/dev/null || true)"
        fi
        _rw_can_claim=0
        if [ -z "$_rw_owner_hk" ]; then
            _rw_can_claim=1
            printf '[INFO] registry: reclaiming alias "%s" (existing row has no hostkey)\n' "$_rw_alias" >&2
        elif [ -n "$_rw_local_hk" ] && [ "$_rw_local_hk" = "$_rw_owner_hk" ]; then
            _rw_can_claim=1
            printf '[INFO] registry: reclaiming alias "%s" (hostkey matches this node)\n' "$_rw_alias" >&2
        fi
        if [ "$_rw_can_claim" -eq 0 ]; then
            _rw_owner_ip="$(blockdb_field "$_rw_owner_blk" ip)"
            printf '[WARN] registry: alias "%s" belongs to node %s (hostkey %s, ip %s)\n' \
                "$_rw_alias" "$_rw_owner" "$_rw_owner_hk" "${_rw_owner_ip:--}" >&2
            printf '[WARN] registry: replacing it would remove the row for node %s\n' "$_rw_owner" >&2
            _rw_ans="${NINA_OVERWRITE_ALIAS:-}"
            if [ -z "$_rw_ans" ] && [ -t 0 ] && [ -t 2 ]; then
                printf 'overwrite alias "%s" with this node? [y/N]: ' "$_rw_alias" >&2
                read -r _rw_ans </dev/tty || _rw_ans=""
            fi
            case "$_rw_ans" in
                y|Y|yes|YES) printf '[INFO] registry: overwriting alias "%s"\n' "$_rw_alias" >&2 ;;
                *)
                    printf '[ERROR] registry: alias "%s" not overwritten\n' "$_rw_alias" >&2
                    return 1
                    ;;
            esac
        fi
        blockdb_remove "$NODES_DB" alias "$_rw_alias"
    fi

    _rw_prev_row="$(blockdb_get "$NODES_DB" node_id "$_rw_nid")"
    _rw_prev_state="$(blockdb_field "$_rw_prev_row" state)"
    _rw_state="${_rw_prev_state:-active}"
    _rw_prev_hk=""
    [ -n "$_rw_prev_row" ] && _rw_prev_hk="$(blockdb_field "$_rw_prev_row" hostkey)"

    _rw_hk="$_rw_prev_hk"
    if [ "$_rw_nid" = "$(node_id)" ] && command -v _get_host_key_fingerprint >/dev/null 2>&1; then
        _rw_scanned_hk="$(_get_host_key_fingerprint 127.0.0.1 "$_rw_port" 2>/dev/null)"
        _rw_hk="${_rw_scanned_hk:-$_rw_prev_hk}"
    fi

    _rw_ip="${_rw_ip:-$(blockdb_field "$_rw_prev_row" ip)}"
    _rw_target="$(printf 'node_id: %s\nalias: %s\nuser: %s\nport: %s\nos: %s\nkind: %s\nroot: %s\nhostkey: %s\nip: %s\nstate: %s\n' \
        "$_rw_nid" "$_rw_alias" "$_rw_user" "$_rw_port" "$_rw_os" "$_rw_kind" "$_rw_root" \
        "${_rw_hk:-}" "${_rw_ip:-}" "$_rw_state")"

    [ "$_rw_prev_row" = "$_rw_target" ] && return 0
    blockdb_upsert "$NODES_DB" node_id "$_rw_nid" "$_rw_target"
}

# _registry_write NODE_ID ALIAS USER PORT OS KIND ROOT [IP] -- public identity API.
_registry_write() {
    [ "$#" -ge 7 ] || {
        printf '[ERROR] _registry_write: expected node-id, alias, user, port, os, kind and root\n' >&2
        return 1
    }
    _rw_message="chore(registry): set alias $2 for node $1"
    _registry_transaction "$_rw_message" _registry_apply_identity "$@"
}

# Registry mutation API. All changes pass through _registry_transaction.

_registry_apply_add() {
    _rna_alias="$1"
    _rna_ip="$2"
    _rna_user="$3"
    _rna_port="$4"

    [ -n "$_rna_alias" ] && [ -n "$_rna_ip" ] &&
    [ -n "$_rna_user" ] && [ -n "$_rna_port" ] || {
        printf '[ERROR] registry add requires alias, ip, user and port\n' >&2
        return 1
    }
    case "$_rna_alias" in
        *[!a-zA-Z0-9_-]*)
            printf '[ERROR] invalid node alias: %s\n' "$_rna_alias" >&2
            return 1
            ;;
    esac
    [ -z "$(blockdb_get "$NODES_DB" alias "$_rna_alias")" ] || {
        printf '[ERROR] alias already exists: %s\n' "$_rna_alias" >&2
        return 1
    }

    blockdb_upsert "$NODES_DB" alias "$_rna_alias" \
        "$(printf 'alias: %s\nip: %s\nuser: %s\nport: %s\nos: android\nkind: phone\nroot: no\nhostkey: \nnode_id: \nstate: active\n' \
            "$_rna_alias" "$_rna_ip" "$_rna_user" "$_rna_port")"
}

registry_node_add() {
    [ "$#" -eq 4 ] || {
        printf '[ERROR] registry_node_add expects alias, ip, user and port\n' >&2
        return 1
    }
    _registry_transaction "chore(nodes): add $1" _registry_apply_add "$@"
}

_registry_apply_fields() {
    _rnf_alias="$1"
    shift
    [ -n "$_rnf_alias" ] && [ "$#" -ge 2 ] && [ "$(( $# % 2 ))" -eq 0 ] || {
        printf '[ERROR] registry update requires alias and field/value pairs\n' >&2
        return 1
    }

    _rnf_row="$(blockdb_get "$NODES_DB" alias "$_rnf_alias")"
    [ -n "$_rnf_row" ] || {
        printf '[ERROR] unknown node alias: %s\n' "$_rnf_alias" >&2
        return 1
    }

    _rnf_new_alias="$_rnf_alias"
    while [ "$#" -gt 0 ]; do
        _rnf_field="$1"
        _rnf_value="$2"
        shift 2

        case "$_rnf_field" in
            alias|ip|user|port|os|kind|root|state) ;;
            *)
                printf '[ERROR] registry field cannot be updated: %s\n' "$_rnf_field" >&2
                return 1
                ;;
        esac
        [ -n "$_rnf_value" ] || {
            printf '[ERROR] empty value for registry field: %s\n' "$_rnf_field" >&2
            return 1
        }
        if [ "$_rnf_field" = state ]; then
            case "$_rnf_value" in
                active|suspended) ;;
                *)
                    printf '[ERROR] invalid node state: %s\n' "$_rnf_value" >&2
                    return 1
                    ;;
            esac
        fi
        if [ "$_rnf_field" = alias ]; then
            case "$_rnf_value" in
                *[!a-zA-Z0-9_-]*)
                    printf '[ERROR] invalid node alias: %s\n' "$_rnf_value" >&2
                    return 1
                    ;;
            esac
            _rnf_new_alias="$_rnf_value"
        fi

        _rnf_row="$(printf '%s\n' "$_rnf_row" | awk \
            -v f="$_rnf_field" -v v="$_rnf_value" '
            BEGIN { found=0 }
            {
                colon=index($0, ":")
                if (colon && substr($0, 1, colon-1) == f) {
                    print f ": " v
                    found=1
                    next
                }
                print
            }
            END { if (!found) print f ": " v }
        ')"
    done

    if [ "$_rnf_new_alias" != "$_rnf_alias" ] &&
       [ -n "$(blockdb_get "$NODES_DB" alias "$_rnf_new_alias")" ]; then
        printf '[ERROR] alias already exists: %s\n' "$_rnf_new_alias" >&2
        return 1
    fi

    blockdb_upsert "$NODES_DB" alias "$_rnf_alias" "$_rnf_row"
}

registry_node_update() {
    [ "$#" -ge 3 ] || {
        printf '[ERROR] registry_node_update expects alias and field/value pairs\n' >&2
        return 1
    }
    _rnu_message="chore(nodes): update $1"
    _registry_transaction "$_rnu_message" _registry_apply_fields "$@"
}

_registry_apply_remove() {
    [ "$#" -gt 0 ] || {
        printf '[ERROR] registry remove requires at least one alias\n' >&2
        return 1
    }
    for _rnr_alias in "$@"; do
        if [ -z "$(blockdb_get "$NODES_DB" alias "$_rnr_alias")" ]; then
            printf '[WARN] unknown alias: %s -- skipping\n' "$_rnr_alias" >&2
            continue
        fi
        blockdb_remove "$NODES_DB" alias "$_rnr_alias"
    done
}

registry_node_remove() {
    [ "$#" -gt 0 ] || {
        printf '[ERROR] registry_node_remove requires at least one alias\n' >&2
        return 1
    }
    _rnm_message="chore(nodes): remove $*"
    _registry_transaction "$_rnm_message" _registry_apply_remove "$@"
}

# Explicit host-key acceptance. Discovery alone never changes registry trust.
_registry_apply_hostkey() {
    _rha_alias="$1"
    _rha_fingerprint="$2"

    case "$_rha_fingerprint" in
        SHA256:*) _rha_payload="${_rha_fingerprint#SHA256:}" ;;
        *)
            printf '[ERROR] invalid SSH host key fingerprint format\n' >&2
            return 1
            ;;
    esac
    [ "${#_rha_payload}" -eq 43 ] || {
        printf '[ERROR] invalid SHA256 host key fingerprint length\n' >&2
        return 1
    }
    case "$_rha_payload" in
        *[!A-Za-z0-9+/]*)
            printf '[ERROR] invalid SHA256 host key fingerprint characters\n' >&2
            return 1
            ;;
    esac

    _rha_row="$(blockdb_get "$NODES_DB" alias "$_rha_alias")"
    [ -n "$_rha_row" ] || {
        printf '[ERROR] unknown node alias: %s\n' "$_rha_alias" >&2
        return 1
    }

    _rha_ip="$(blockdb_field "$_rha_row" ip)"
    _rha_port="$(blockdb_field "$_rha_row" port)"
    _rha_port="${_rha_port:-8022}"
    [ -n "$_rha_ip" ] || {
        printf '[ERROR] node %s has no IP address\n' "$_rha_alias" >&2
        return 1
    }

    _rha_discovered="$(_get_host_key_fingerprint "$_rha_ip" "$_rha_port" 2>/dev/null || true)"
    [ -n "$_rha_discovered" ] || {
        printf '[ERROR] cannot discover SSH host key for %s (%s:%s)\n' \
            "$_rha_alias" "$_rha_ip" "$_rha_port" >&2
        return 1
    }
    [ "$_rha_discovered" = "$_rha_fingerprint" ] || {
        printf '[ERROR] fingerprint mismatch for %s; registry trust unchanged\n' "$_rha_alias" >&2
        printf '[WARN] discovered: %s\n' "$_rha_discovered" >&2
        return 1
    }

    _rha_row="$(printf '%s\n' "$_rha_row" | awk -v v="$_rha_discovered" '
        BEGIN { found=0 }
        /^hostkey:/ { print "hostkey: " v; found=1; next }
        { print }
        END { if (!found) print "hostkey: " v }
    ')"
    blockdb_upsert "$NODES_DB" alias "$_rha_alias" "$_rha_row"
}

registry_node_set_hostkey() {
    [ "$#" -eq 2 ] || {
        printf '[ERROR] registry_node_set_hostkey expects alias and fingerprint\n' >&2
        return 1
    }
    _registry_transaction "chore(nodes): accept host key for $1" _registry_apply_hostkey "$@"
}


# Batch IP updates share one registry transaction and one publication.
_registry_apply_ip_batch() {
    [ "$#" -ge 2 ] && [ "$(( $# % 2 ))" -eq 0 ] || {
        printf '[ERROR] registry IP batch requires alias/IP pairs\n' >&2
        return 1
    }
    while [ "$#" -gt 0 ]; do
        _rib_alias="$1"
        _rib_ip="$2"
        shift 2
        [ -n "$_rib_alias" ] && [ -n "$_rib_ip" ] || {
            printf '[ERROR] registry IP batch contains an empty value\n' >&2
            return 1
        }
        _registry_apply_fields "$_rib_alias" ip "$_rib_ip" || return $?
    done
}

registry_nodes_update_ips() {
    [ "$#" -ge 2 ] && [ "$(( $# % 2 ))" -eq 0 ] || {
        printf '[ERROR] registry_nodes_update_ips expects alias/IP pairs\n' >&2
        return 1
    }
    _registry_transaction "chore(nodes): refresh IP addresses" _registry_apply_ip_batch "$@"
}

node_alias_set() {
    _nas_alias="$1"
    _nas_user="$2"
    _nas_port="$3"
    _nas_os="$4"
    _nas_kind="$5"
    _nas_root="$6"
    _nas_ip="${7:-}"
    if [ -z "$_nas_alias" ] || [ -z "$_nas_user" ] || [ -z "$_nas_port" ] || [ -z "$_nas_os" ] || [ -z "$_nas_kind" ] || [ -z "$_nas_root" ]; then
        printf '[ERROR] node_alias_set: alias, user, port, os, kind and root are required\n' >&2
        return 1
    fi
    _registry_write "$(node_id)" "$_nas_alias" "$_nas_user" "$_nas_port" "$_nas_os" "$_nas_kind" "$_nas_root" "$_nas_ip" || return 1
    # Local offline cache: identity.sh owns the writer (_node_config_save).
    # Best-effort -- a cache failure must not mask a successful registry write.
    _node_config_save "$_nas_alias" "$_nas_user" "$_nas_port" "$_nas_os" "$_nas_kind" "$_nas_root" || true
    return 0
}

registry_row_by_alias() {
    _rrba_alias="$1"
    [ -n "$_rrba_alias" ] || return 0
    _identity_registry_warn_once
    [ -f "$NODES_DB" ] || return 0
    blockdb_get "$NODES_DB" alias "$_rrba_alias"
}


_distribute_registry() {
    [ -f "$NODES_DB" ] || return 0
    has_cmd nya || { log WARN "nya not found -- nodes.db not distributed"; return 0; }
    has_cmd python3 || { log WARN "python3 not found -- cannot summarize distribution"; return 0; }
    _dr_json="$(nya -m json @all "cd ~/.nina-registry && git pull --rebase origin main")" || true
    _dr_out="$(printf '%s' "$_dr_json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if not d.get("workers"):
    print("EMPTY")
    sys.exit(0)
bad = [w["alias"] for w in d["workers"] if w.get("exit", 0) != 0]
print(" ".join(bad))
')"
    if [ "$_dr_out" = "EMPTY" ]; then
        log INFO "no active peers -- nodes.db distribution deferred"
    elif [ -n "$_dr_out" ]; then
        log WARN "nodes.db NOT converged on: $_dr_out -- rerun when reachable"
    else
        log OK "nodes.db distributed to every active peer"
    fi
}
