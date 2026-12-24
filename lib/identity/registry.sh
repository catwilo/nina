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
    _rsl_dir="$1"
    [ "$(git -C "$_rsl_dir" branch --show-current)" = main ] || {
        printf '[ERROR] registry must be on main: %s\n' "$_rsl_dir" >&2
        return 1
    }
    _rsl_dirty="$(git -C "$_rsl_dir" status --porcelain --untracked-files=all)" || return 1
    if [ -n "$_rsl_dirty" ]; then
        printf '[ERROR] registry worktree is dirty: %s\n%s\n' "$_rsl_dir" "$_rsl_dirty" >&2
        return 1
    fi
    git -C "$_rsl_dir" pull --ff-only origin main || return 1
    [ "$(git -C "$_rsl_dir" rev-parse HEAD)" = "$(git -C "$_rsl_dir" rev-parse origin/main)" ] || {
        printf '[ERROR] registry main contains unpublished local commits: %s\n' "$_rsl_dir" >&2
        return 1
    }
}

# Keep every registered node, including suspended ones, assigned a unique letter.
# Existing letters are reserved before filling gaps in registry order.
_registry_backfill_letters() {
    _rbl_tmp="$(mktemp "$NODES_DB.XXXXXX")" || return 1
    if ! awk '
        BEGIN { RS="" }
        {
            if ($0 == "") next
            record[++count] = $0
            n = split($0, lines, "\n")
            for (i = 1; i <= n; i++) {
                if (lines[i] ~ /^short_prefix: /) {
                    letter[count] = substr(lines[i], 15)
                    break
                }
            }
            if (letter[count] != "") {
                if (letter[count] !~ /^[A-Z]$/ || used[letter[count]]++) {
                    printf "[ERROR] invalid or duplicate short node letter: %s\n", letter[count] > "/dev/stderr"
                    bad = 1
                }
            }
        }
        END {
            if (bad) exit 1
            alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            for (r = 1; r <= count; r++) {
                if (letter[r] == "") {
                    for (j = 1; j <= length(alphabet); j++) {
                        candidate = substr(alphabet, j, 1)
                        if (!used[candidate]) { letter[r] = candidate; used[candidate] = 1; break }
                    }
                    if (letter[r] == "") {
                        print "[ERROR] no short node letters remain" > "/dev/stderr"
                        exit 1
                    }
                }
            }
            for (r = 1; r <= count; r++) {
                n = split(record[r], lines, "\n")
                found = 0
                if (r > 1) print ""
                for (i = 1; i <= n; i++) {
                    if (lines[i] ~ /^short_prefix: /) {
                        print "short_prefix: " letter[r]
                        found = 1
                    } else print lines[i]
                }
                if (!found) print "short_prefix: " letter[r]
            }
        }
    ' "$NODES_DB" > "$_rbl_tmp"; then
        rm -f "$_rbl_tmp"
        return 1
    fi
    mv -f "$_rbl_tmp" "$NODES_DB"
}

# Build from a private index. Rejected pushes leave the working copy intact.
_registry_commit_candidate() (
    cd "$1" || exit 1
    GIT_INDEX_FILE="$2/index"
    export GIT_INDEX_FILE
    _rcc_blob="$(git hash-object -w "$2/nodes.db")" || exit 1
    git read-tree "$3" &&
        git update-index --add --cacheinfo "100644,$_rcc_blob,nodes.db" || exit 1
    _rcc_tree="$(git write-tree)" || exit 1
    git commit-tree "$_rcc_tree" -p "$3" -m "$4"
)

_registry_publish() {
    _rp_dir="$1" _rp_base="$2" _rp_commit="$3"
    if git -C "$_rp_dir" push origin "$_rp_commit:refs/heads/main"; then
        :
    else
        git -C "$_rp_dir" fetch origin main || return 1
        if ! git -C "$_rp_dir" merge-base --is-ancestor "$_rp_commit" FETCH_HEAD; then
            # A new base requires reapplying the operation, not merging the DB file.
            [ "$(git -C "$_rp_dir" rev-parse FETCH_HEAD)" = "$_rp_base" ] && return 1
            return 75
        fi
    fi
    git -C "$_rp_dir" merge --ff-only "$_rp_commit" || {
        printf '[ERROR] registry published; local update failed in %s\n' "$_rp_dir" >&2
        return 1
    }
}

_registry_transaction() (
    _rt_message="$1" _rt_operation="$2"
    shift 2
    _rt_dir="$(dirname "$NODES_DB")"
    _rt_db="$NODES_DB"
    [ -e "$_rt_dir/.git" ] && [ "$(basename "$_rt_db")" = nodes.db ] || {
        printf '[ERROR] registry repository missing or invalid: %s\n' "$_rt_dir" >&2
        exit 1
    }
    _rt_tmp="$(mktemp -d "${TMPDIR:-/tmp}/nina-registry.XXXXXX")" || exit 1
    trap 'rm -rf "$_rt_tmp"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    for _rt_attempt in 1 2 3; do
        _registry_sync_local "$_rt_dir" || exit 1
        _rt_base="$(git -C "$_rt_dir" rev-parse HEAD)" || exit 1
        _rt_candidate="$_rt_tmp/nodes.db"
        if [ -f "$_rt_db" ]; then
            cp "$_rt_db" "$_rt_candidate" || exit 1
        else
            : > "$_rt_candidate" || exit 1
        fi
        (NODES_DB="$_rt_candidate"; export NODES_DB;
         "$_rt_operation" "$@" && _registry_backfill_letters) || exit $?
        cmp -s "$_rt_candidate" "$_rt_db" && exit 0

        _rt_commit="$(_registry_commit_candidate "$_rt_dir" "$_rt_tmp" "$_rt_base" "$_rt_message")" || exit 1
        if _registry_publish "$_rt_dir" "$_rt_base" "$_rt_commit"; then
            log OK "registry published"
            _distribute_registry || log WARN "registry published with pending peers; retry with nina distribute"
            exit 0
        else
            [ "$?" -eq 75 ] || exit 1
        fi
        log WARN "registry updated by another writer (attempt $_rt_attempt)"
    done
    log ERROR "registry publication could not converge after concurrent updates"
    exit 1
)

# Validate values before they enter the newline-delimited registry or SSH arguments.
_registry_validate_field() {
    case "$1" in
        alias|node_id|user|os|kind)
            case "$2" in ''|[-]*|*[!a-zA-Z0-9_.-]*) return 1 ;; esac
            if [ "$1" = alias ]; then
                case "$2" in *[!a-zA-Z0-9_-]*) return 1 ;; esac
            fi
            ;;
        port)
            case "$2" in ''|*[!0-9]*) return 1 ;; esac
            [ "${#2}" -le 5 ] && [ "$2" -ge 1 ] && [ "$2" -le 65535 ] || return 1
            ;;
        ip)
            printf '%s\n' "$2" | awk -F. 'NF != 4 {exit 1} {for(i=1;i<=4;i++) if ($i !~ /^[0-9]+$/ || $i>255) exit 1} END {if (NR != 1) exit 1}' || return 1
            ;;
        root) case "$2" in yes|no) ;; *) return 1 ;; esac ;;
        state) case "$2" in active|suspended) ;; *) return 1 ;; esac ;;
        *) return 1 ;;
    esac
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
    _rw_mode="${9:-upsert}"
    _rw_existing="$(blockdb_get "$NODES_DB" node_id "$_rw_nid")"
    if [ "$_rw_mode" = create ] && [ -n "$_rw_existing" ]; then
        printf '[ERROR] node-id already registered: %s\n' "$_rw_nid" >&2
        return 1
    fi
    _rw_user="${_rw_user:-$(blockdb_field "$_rw_existing" user)}"
    _rw_port="${_rw_port:-$(blockdb_field "$_rw_existing" port)}"
    _rw_os="${_rw_os:-$(blockdb_field "$_rw_existing" os)}"
    _rw_kind="${_rw_kind:-$(blockdb_field "$_rw_existing" kind)}"
    _rw_root="${_rw_root:-$(blockdb_field "$_rw_existing" root)}"
    _rw_user="${_rw_user:-u}" _rw_port="${_rw_port:-8022}" _rw_os="${_rw_os:-linux}"
    _rw_kind="${_rw_kind:-laptop}" _rw_root="${_rw_root:-no}"
    if [ -z "$_rw_nid" ] || [ -z "$_rw_alias" ] || [ -z "$_rw_user" ] ||
       [ -z "$_rw_port" ] || [ -z "$_rw_os" ] || [ -z "$_rw_kind" ] ||
       [ -z "$_rw_root" ]; then
        printf '[ERROR] registry identity requires node-id, alias, user, port, os, kind and root\n' >&2
        return 1
    fi

    _registry_validate_field node_id "$_rw_nid" &&
        _registry_validate_field alias "$_rw_alias" &&
        _registry_validate_field user "$_rw_user" &&
        _registry_validate_field port "$_rw_port" &&
        _registry_validate_field os "$_rw_os" &&
        _registry_validate_field kind "$_rw_kind" &&
        _registry_validate_field root "$_rw_root" || {
        printf '[ERROR] invalid identity fields\n' >&2
        return 1
    }
    if [ -n "$_rw_ip" ]; then _registry_validate_field ip "$_rw_ip" || return 1; fi

    _rw_owner_blk="$(blockdb_get "$NODES_DB" alias "$_rw_alias")"
    _rw_owner="$([ -n "$_rw_owner_blk" ] && blockdb_field "$_rw_owner_blk" node_id || printf '')"
    _rw_owner_hk="$([ -n "$_rw_owner_blk" ] && blockdb_field "$_rw_owner_blk" hostkey || printf '')"

    if [ -n "$_rw_owner" ] && [ "$_rw_owner" != "$_rw_nid" ]; then
        if [ "$_rw_mode" = create ]; then
            printf '[ERROR] alias already registered: %s\n' "$_rw_alias" >&2
            return 1
        fi
        _rw_local_hk=""
        if [ "$_rw_nid" = "$(node_id)" ] && command -v _get_host_key_fingerprint >/dev/null 2>&1; then
            _rw_local_hk="$(_get_host_key_fingerprint 127.0.0.1 "$_rw_port" "$_rw_owner_hk" 2>/dev/null || true)"
        fi
        _rw_can_claim=0
        if [ -n "$_rw_local_hk" ] && [ "$_rw_local_hk" = "$_rw_owner_hk" ]; then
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
        blockdb_remove "$NODES_DB" alias "$_rw_alias" || return 1
    fi

    _rw_prev_row="$(blockdb_get "$NODES_DB" node_id "$_rw_nid")"
    if [ -z "$_rw_prev_row" ]; then
        _rw_prev_row="$(blockdb_get "$NODES_DB" alias "$_rw_alias")"
    fi
    _rw_prev_state="$(blockdb_field "$_rw_prev_row" state)"
    _rw_state="${_rw_prev_state:-active}"
    _rw_task_prefix="$(blockdb_field "$_rw_prev_row" task_prefix)"
    if [ -z "$_rw_task_prefix" ]; then
        _rw_digest="$(printf '%s' "$_rw_nid" | sha256sum | cut -c1-16)" || return 1
        _rw_task_prefix="N${_rw_digest}"
    fi
    _rw_short_prefix="$(blockdb_field "$_rw_prev_row" short_prefix)"
    _rw_prev_hk=""
    [ -n "$_rw_prev_row" ] && _rw_prev_hk="$(blockdb_field "$_rw_prev_row" hostkey)"

    _rw_hk="$_rw_prev_hk"
    if [ -z "$_rw_hk" ] && [ "$_rw_nid" = "$(node_id)" ] &&
       command -v _get_host_key_fingerprint >/dev/null 2>&1; then
        _rw_scanned_hk="$(_get_host_key_fingerprint 127.0.0.1 "$_rw_port" 2>/dev/null)"
        _rw_hk="${_rw_scanned_hk:-$_rw_prev_hk}"
    fi

    _rw_ip="${_rw_ip:-$(blockdb_field "$_rw_prev_row" ip)}"
    _rw_target="$(printf 'node_id: %s\nalias: %s\nuser: %s\nport: %s\nos: %s\nkind: %s\nroot: %s\nhostkey: %s\nip: %s\nstate: %s\ntask_prefix: %s\nshort_prefix: %s\n' \
        "$_rw_nid" "$_rw_alias" "$_rw_user" "$_rw_port" "$_rw_os" "$_rw_kind" "$_rw_root" \
        "${_rw_hk:-}" "${_rw_ip:-}" "$_rw_state" "$_rw_task_prefix" "$_rw_short_prefix")"

    [ "$_rw_prev_row" = "$_rw_target" ] && return 0
    if [ -n "$_rw_owner_blk" ] && [ -z "$_rw_owner" ]; then
        blockdb_remove "$NODES_DB" alias "$_rw_alias" || return 1
    fi
    blockdb_upsert "$NODES_DB" node_id "$_rw_nid" "$_rw_target"
}

nina_node_prefix_ensure() {
    _npe_row="$(node_registry_row)"
    _npe_prefix="$(blockdb_field "$_npe_row" task_prefix)"
    case "$_npe_prefix" in N????????????????) printf '%s\n' "$_npe_prefix"; return 0 ;; esac
    [ -n "$_npe_row" ] || {
        printf '[ERROR] this node is not registered; run nina self-register\n' >&2
        return 1
    }
    printf '[ERROR] registered node has no task prefix; run nina self-register to assign one\n' >&2
    return 1
}

nina_node_letter_ensure() {
    _nle_row="$(node_registry_row)"
    _nle_letter="$(blockdb_field "$_nle_row" short_prefix)"
    case "$_nle_letter" in [A-Z]) printf '%s\n' "$_nle_letter"; return 0 ;; esac
    printf '[ERROR] no short node letter; run nina self-register\n' >&2
    return 1
}

_registry_apply_letter() {
    _ral_letter="$1"
    _ral_alias="${2:-}"
    case "$_ral_letter" in [A-Z]) ;; *) printf '[ERROR] letter must be A-Z\n' >&2; return 2 ;; esac
    if [ -n "$_ral_alias" ]; then
        _ral_row="$(blockdb_get "$NODES_DB" alias "$_ral_alias")"
        _ral_id="$(blockdb_field "$_ral_row" node_id)"
    else
        _ral_id="$(node_id)" || return 1
        _ral_row="$(blockdb_get "$NODES_DB" node_id "$_ral_id")"
    fi
    [ -n "$_ral_row" ] || { printf '[ERROR] register this node first\n' >&2; return 1; }
    _ral_owner="$(blockdb_get "$NODES_DB" short_prefix "$_ral_letter")"
    if [ -n "$_ral_owner" ] && [ "$(blockdb_field "$_ral_owner" node_id)" != "$_ral_id" ]; then
        printf '[ERROR] letter %s belongs to another node\n' "$_ral_letter" >&2
        return 1
    fi
    _ral_updated="$(printf '%s\n' "$_ral_row" | awk -v value="$_ral_letter" '
        /^short_prefix: / { print "short_prefix: " value; found=1; next }
        { print }
        END { if (!found) print "short_prefix: " value }
    ')" || return 1
    blockdb_upsert "$NODES_DB" node_id "$_ral_id" "$_ral_updated"
}

nina_node_letter_set() {
    if [ "$#" -eq 2 ]; then
        _registry_transaction "chore(registry): set short node letter $2 for $1" _registry_apply_letter "$2" "$1"
    else
        _registry_transaction "chore(registry): set short node letter $1" _registry_apply_letter "$1"
    fi
}

# _registry_write NODE_ID ALIAS USER PORT OS KIND ROOT [IP] [MODE] -- public identity API.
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
    _registry_validate_field alias "$_rna_alias" && _registry_validate_field ip "$_rna_ip" &&
        _registry_validate_field user "$_rna_user" && _registry_validate_field port "$_rna_port" || {
        printf '[ERROR] invalid registry add fields\n' >&2; return 1
    }
    [ -z "$(blockdb_get "$NODES_DB" alias "$_rna_alias")" ] || {
        printf '[ERROR] alias already exists: %s\n' "$_rna_alias" >&2
        return 1
    }

    blockdb_upsert "$NODES_DB" alias "$_rna_alias" \
        "$(printf 'alias: %s\nip: %s\nuser: %s\nport: %s\nos: \nkind: \nroot: no\nhostkey: \nnode_id: \nstate: active\n' \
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
        _registry_validate_field "$_rnf_field" "$_rnf_value" || {
            printf '[ERROR] invalid registry field: %s\n' "$_rnf_field" >&2
            return 1
        }
        if [ "$_rnf_field" = alias ]; then _rnf_new_alias="$_rnf_value"; fi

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
        blockdb_remove "$NODES_DB" alias "$_rnr_alias" || return 1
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

    _rha_discovered="$(_get_host_key_fingerprint "$_rha_ip" "$_rha_port" "$_rha_fingerprint" 2>/dev/null || true)"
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
