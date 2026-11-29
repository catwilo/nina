#!/bin/sh
# devices.sh -- nina devices (nodes.db, tailscale-only).

_do_devices() {
    _dev_sub="${1:-list}"
    case "$_dev_sub" in
        list|all|add|edit|rename|remove|update-ip|refresh-ips|suspend|resume|node-set|node-add|registry-set|hostkey-refresh|hostkey-accept)
            if [ "$#" -gt 0 ]; then
                shift
            fi
            ;;
        -h|--help) _devices_usage >&2; exit 0 ;;
        *) printf '[ERROR] unknown devices subcommand: %s\n' "$_dev_sub" >&2; _devices_usage >&2; exit 1 ;;
    esac
    case "$_dev_sub" in
        list) _devices_list ;;
        all) _devices_all ;;
        node-set) _devices_node_set "$@" ;;
        node-add) _devices_node_add "$@" ;;
        registry-set) _devices_registry_set "$@" ;;
        add) _devices_add "$@" ;;
        edit) _devices_edit "$@" ;;
        rename) _devices_rename "$@" ;;
        remove) _devices_remove "$@" ;;
        update-ip) _devices_update_ip "$@" ;;
        suspend) _devices_set_state "${1:-}" suspended suspend ;;
        resume) _devices_set_state "${1:-}" active resume ;;
        refresh-ips) _devices_refresh_ips ;;
        hostkey-refresh) _devices_hostkey_refresh ;;
        hostkey-accept) _devices_hostkey_accept "$@" ;;
    esac
}

_devices_usage() {
    cat <<'USAGE'
usage: nina devices <subcommand> [options]

subcommands:
  list              emit active remote nodes + local (nya consumes this)
  all               list every node with its state
  add <alias> <ip> <user> [port]  register manually
  edit <alias>      interactive edit
  rename <old> <new>  rename alias
  remove <alias> [alias...]  remove devices
  update-ip <alias> <ip>  set device IP
  refresh-ips       refresh local IP from tun0; peers from tailscale CLI
  suspend <alias>   mark suspended (excluded from nina status)
  resume <alias>    mark active again
  node-set <alias> [user] [port] [os] [kind] [root]  set THIS node identity
  node-add <node-id> <alias> <user> <port> <os> <kind> <root>  register another node
  registry-set <node-id> <alias> [user] [port] [os] [kind] [root]  edit any node
  hostkey-refresh   discover and compare SSH host keys; never changes trust
  hostkey-accept <alias> <SHA256-fingerprint>
                    accept only after independent verification; must match a fresh scan
USAGE
}

_devices_emit() {
    _de_alias="$1"; _de_ip="$2"; _de_user="$3"; _de_port="$4"; _de_os="$5"; _de_state="${6:-}"
    _de_kind="$(platform_type "$_de_os")"
    [ -n "$_de_port" ] || _de_port=8022
    if [ -n "$_de_state" ]; then
        printf '%s %s %s %s %s %s %s\n' "$_de_alias" "${_de_ip:--}" "${_de_user:--}" "$_de_port" "$_de_kind" "${_de_os:--}" "$_de_state"
    else
        printf '%s %s %s %s %s %s\n' "$_de_alias" "${_de_ip:--}" "${_de_user:--}" "$_de_port" "$_de_kind" "${_de_os:--}"
    fi
}

_devices_require_db() {
    if [ -f "$NODES_DB" ] && [ -s "$NODES_DB" ]; then
        return 0
    fi
    printf '[ERROR] nodes.db missing or empty: %s\n' "$NODES_DB" >&2
    return 1
}

_devices_list() {
    _skip_local="${1:-0}"
    _devices_require_db || return 1
    _me="$(node_alias)"
    if [ "$_skip_local" -eq 0 ]; then
        [ -n "$_me" ] || { printf '[ERROR] local node not registered -- run: nina self-register\n' >&2; return 1; }
        _me_blk="$(blockdb_get "$NODES_DB" alias "$_me")"
        [ -n "$_me_blk" ] || { printf '[ERROR] local node %s absent from %s\n' "$_me" "$NODES_DB" >&2; return 1; }
        _devices_emit "$_me" \
            "$(blockdb_field "$_me_blk" ip)" \
            "$(blockdb_field "$_me_blk" user)" \
            "$(blockdb_field "$_me_blk" port)" \
            "$(blockdb_field "$_me_blk" os)"
    fi
    blockdb_aliases "$NODES_DB" | while IFS= read -r _alias; do
        [ -n "$_alias" ] || continue
        [ -n "$_me" ] && [ "$_alias" = "$_me" ] && continue
        _blk="$(blockdb_get "$NODES_DB" alias "$_alias")"
        [ -n "$_blk" ] || continue
        _st="$(blockdb_field "$_blk" state)"; _st="${_st:-active}"
        [ "$_st" = "active" ] || continue
        _devices_emit "$_alias" \
            "$(blockdb_field "$_blk" ip)" \
            "$(blockdb_field "$_blk" user)" \
            "$(blockdb_field "$_blk" port)" \
            "$(blockdb_field "$_blk" os)"
    done
}
_devices_all() {
    _devices_require_db || return 1
    blockdb_aliases "$NODES_DB" | while IFS= read -r _alias; do
        [ -n "$_alias" ] || continue
        _blk="$(blockdb_get "$NODES_DB" alias "$_alias")"
        [ -n "$_blk" ] || continue
        _st="$(blockdb_field "$_blk" state)"; _st="${_st:-active}"
        _devices_emit "$_alias" \
            "$(blockdb_field "$_blk" ip)" \
            "$(blockdb_field "$_blk" user)" \
            "$(blockdb_field "$_blk" port)" \
            "$(blockdb_field "$_blk" os)" \
            "$_st"
    done
}

_devices_add() {
    [ $# -ge 3 ] || { printf 'usage: nina devices add <alias> <ip> <user> [port]\n' >&2; return 1; }
    _alias="$1"; _ip="$2"; _user="$3"; _port="${4:-8022}"
    registry_node_add "$_alias" "$_ip" "$_user" "$_port" || return $?
    log OK "registered '$_alias' ip=$_ip user=$_user port=$_port"
    if reachable_ssh "$_ip" "$_port"; then
        log OK "ssh check: $_ip:$_port reachable"
    else
        log WARN "ssh check: $_ip:$_port not reachable"
    fi
}

_devices_edit() {
    [ $# -ge 1 ] || { printf 'usage: nina devices edit <alias>\n' >&2; return 1; }
    _alias="$1"
    [ -f "$NODES_DB" ] || { printf '[INFO] no devices registered\n' >&2; return 0; }
    _row="$(blockdb_get "$NODES_DB" alias "$_alias")"
    [ -n "$_row" ] || { log ERROR "unknown alias: '$_alias'"; return 1; }
    _cur_alias="$(blockdb_field "$_row" alias)"
    _cur_ip="$(blockdb_field "$_row" ip)"
    _cur_user="$(blockdb_field "$_row" user)"
    _cur_port="$(blockdb_field "$_row" port)"; [ -n "$_cur_port" ] || _cur_port=8022
    printf '\nEditing device: %s\n' "$_alias" >&2
    _new_alias="$(_prompt_field "alias" "$_cur_alias")"
    _new_ip="$(_prompt_field "ip" "$_cur_ip")"
    _new_user="$(_prompt_field "user" "$_cur_user")"
    _new_port="$(_prompt_field "port" "$_cur_port")"
    registry_node_update "$_alias" \
        alias "$_new_alias" ip "$_new_ip" user "$_new_user" port "$_new_port" || return $?
    known_hosts_sync_device "$_new_alias" "$_cur_ip" "$_new_ip" "$_cur_port"
    log OK "updated '$_alias' -> alias=$_new_alias ip=$_new_ip"
}

_devices_rename() {
    [ $# -ge 2 ] || { printf 'usage: nina devices rename <old> <new>\n' >&2; return 1; }
    _old="$1"; _new="$2"
    registry_node_update "$_old" alias "$_new" || return $?
    log OK "renamed '$_old' -> '$_new'"
}

_devices_remove() {
    [ $# -ge 1 ] || { printf 'usage: nina devices remove <alias> [alias...]\n' >&2; return 1; }
    [ -f "$NODES_DB" ] || { printf '[INFO] no devices registered\n' >&2; return 0; }
    _rm_entries=""
    for _alias in "$@"; do
        _row="$(blockdb_get "$NODES_DB" alias "$_alias")"
        [ -n "$_row" ] || continue
        _ip="$(blockdb_field "$_row" ip)"
        _port="$(blockdb_field "$_row" port)"; [ -n "$_port" ] || _port=8022
        _rm_entries="${_rm_entries}${_ip} ${_port}
"
    done
    registry_node_remove "$@" || return $?
    printf '%s' "$_rm_entries" |
        while read -r _ip _port; do
            [ -n "$_ip" ] || continue
            known_hosts_remove_ip "$_ip" "$_port"
        done
}

_devices_update_ip() {
    [ $# -ge 2 ] || { printf 'usage: nina devices update-ip <alias> <newip>\n' >&2; return 1; }
    _alias="$1"; _new_ip="$2"
    [ -f "$NODES_DB" ] || { printf '[INFO] no devices registered\n' >&2; return 0; }
    _row="$(blockdb_get "$NODES_DB" alias "$_alias")"
    [ -n "$_row" ] || { log ERROR "unknown alias: '$_alias'"; return 1; }
    _old_ip="$(blockdb_field "$_row" ip)"
    _port="$(blockdb_field "$_row" port)"; [ -n "$_port" ] || _port=8022
    registry_node_update "$_alias" ip "$_new_ip" || return $?
    known_hosts_sync_device "$_alias" "$_old_ip" "$_new_ip" "$_port"
    log OK "updated '$_alias': ip $_old_ip -> $_new_ip"
}

_devices_refresh_ips() {
    [ -f "$NODES_DB" ] && [ -s "$NODES_DB" ] || {
        log WARN "no nodes.db -- nothing to refresh"
        return 0
    }

    _my_nid="$(node_id)"
    _my_ip="$(detect_tailscale_ip 2>/dev/null || true)"
    _ts_json=""

    if has_cmd tailscale && has_cmd jq; then
        _ts_json="$(tailscale status --json 2>/dev/null || true)"
    else
        log INFO "tailscale CLI or jq unavailable -- peer IP refresh skipped"
    fi

    set --
    _refresh_count=0

    for _alias in $(blockdb_aliases "$NODES_DB"); do
        _blk="$(blockdb_get "$NODES_DB" alias "$_alias")"
        [ -n "$_blk" ] || continue

        _node_id="$(blockdb_field "$_blk" node_id)"
        _old_ip="$(blockdb_field "$_blk" ip)"
        _new_ip=""

        if [ "$_node_id" = "$_my_nid" ]; then
            if [ -n "$_my_ip" ]; then
                _new_ip="$_my_ip"
            else
                log WARN "no local tailscale IP -- local row not refreshed"
                continue
            fi
        else
            [ -z "$_old_ip" ] || continue
            [ -n "$_ts_json" ] || continue
            _new_ip="$(printf '%s' "$_ts_json" |
                jq -r --arg h "$_alias" \
                    '.Peer // {} | to_entries[] | .value | select(.HostName == $h) | .TailscaleIPs[0] // empty' \
                    2>/dev/null | head -1)"
            [ "$_new_ip" != "null" ] || _new_ip=""
        fi

        [ -n "$_new_ip" ] && [ "$_new_ip" != "$_old_ip" ] || continue
        set -- "$@" "$_alias" "$_new_ip"
        _refresh_count=$((_refresh_count + 1))
    done

    [ "$_refresh_count" -gt 0 ] || {
        log INFO "all known node IPs are current"
        return 0
    }

    registry_nodes_update_ips "$@" || return $?
    log OK "refreshed IP addresses for $_refresh_count node(s)"
}

_devices_set_state() {
    _ss_alias="$1"; _ss_state="$2"; _ss_cmd="$3"
    [ -n "$_ss_alias" ] || { printf 'usage: nina devices %s <alias>\n' "$_ss_cmd" >&2; return 1; }
    registry_node_update "$_ss_alias" state "$_ss_state" || return $?
    log OK "$_ss_alias: $_ss_state"
}

_devices_node_set() {
    [ $# -ge 1 ] || { printf 'usage: nina devices node-set <alias> [user] [port] [os] [kind] [root]\n' >&2; exit 1; }
    _alias="$1"
    _user="${2:-u}"
    _port="${3:-8022}"
    _os="${4:-$(detect_os 2>/dev/null || printf 'linux')}"
    _kind="${5:-$(detect_kind 2>/dev/null || printf 'laptop')}"
    _root="${6:-no}"
    if node_alias_set "$_alias" "$_user" "$_port" "$_os" "$_kind" "$_root"; then
        log OK "node identity set: $_alias ($(node_id)) user=$_user port=$_port"
    else
        log WARN "node identity set failed"
    fi
}

_devices_node_add() {
    [ $# -ge 7 ] || { printf 'usage: nina devices node-add <node-id> <alias> <user> <port> <os> <kind> <root>\n' >&2; exit 1; }
    _nid="$1"; _alias="$2"; _user="$3"; _port="$4"; _os="$5"; _kind="$6"; _root="$7"
    if [ -f "$NODES_DB" ] && [ -n "$(blockdb_get "$NODES_DB" node_id "$_nid")" ]; then
        log ERROR "node-id '$_nid' already registered"; exit 1
    fi
    if _registry_write "$_nid" "$_alias" "$_user" "$_port" "$_os" "$_kind" "$_root"; then
        log OK "node added: $_alias ($_nid)"
    else
        log WARN "node add failed: $_alias ($_nid)"
    fi
}

_devices_registry_set() {
    [ $# -ge 2 ] || { printf 'usage: nina devices registry-set <node-id> <alias> [user] [port] [os] [kind] [root]\n' >&2; exit 1; }
    _nid="$1"; _alias="$2"; _user="${3:-u}"; _port="${4:-8022}"; _os="${5:-linux}"; _kind="${6:-laptop}"; _root="${7:-no}"
    if _registry_write "$_nid" "$_alias" "$_user" "$_port" "$_os" "$_kind" "$_root"; then
        log OK "registry updated: $_alias ($_nid)"
    else
        log WARN "registry update failed: $_alias ($_nid)"
    fi
}

_devices_hostkey_accept() {
    [ "$#" -eq 2 ] || {
        printf 'usage: nina devices hostkey-accept <alias> <SHA256-fingerprint>\n' >&2
        return 1
    }

    _ha_alias="$1"
    _ha_fingerprint="$2"

    registry_node_set_hostkey "$_ha_alias" "$_ha_fingerprint" || return $?
    log OK "host key accepted for $_ha_alias ($_ha_fingerprint)"
}


_devices_hostkey_refresh() {
    [ -f "$NODES_DB" ] || {
        printf '[INFO] no devices registered\n' >&2
        return 0
    }

    for _alias in $(blockdb_aliases "$NODES_DB"); do
        _blk="$(blockdb_get "$NODES_DB" alias "$_alias")"
        [ -n "$_blk" ] || continue
        _ip="$(blockdb_field "$_blk" ip)"
        _port="$(blockdb_field "$_blk" port)"
        _port="${_port:-8022}"
        _stored="$(blockdb_field "$_blk" hostkey)"

        [ -n "$_ip" ] || {
            log WARN "hostkey discovery skipped for '$_alias' (no IP)"
            continue
        }

        _discovered="$(_get_host_key_fingerprint "$_ip" "$_port" 2>/dev/null || true)"
        [ -n "$_discovered" ] || {
            log WARN "hostkey discovery failed for '$_alias' ($_ip:$_port)"
            continue
        }

        if [ "$_stored" = "$_discovered" ]; then
            log OK "hostkey unchanged for '$_alias' ($_discovered)"
        elif [ -z "$_stored" ]; then
            log WARN "untrusted hostkey candidate for '$_alias': $_discovered"
        else
            log WARN "hostkey mismatch for '$_alias': stored=$_stored discovered=$_discovered; stored trust unchanged"
        fi
    done
}

_do_status() {
    _status_remote_only=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --remote-only) _status_remote_only=1; shift ;;
            -h|--help)
                cat <<'USAGE'
usage: nina status [--remote-only]

  nina status                 Emit "alias ip user port kind os", one node
                              per line. The FIRST line is always the local
                              node; every following line is an ACTIVE remote
                              node. Suspended nodes are omitted.
  nina status --remote-only   Emit remote active nodes only, no local line.
                              This is the machine source nya consumes.
                              Use `nina devices all` to see suspended nodes.
USAGE
                return 0 ;;
            *) printf '[ERROR] nina status: unknown argument: %s\n' "$1" >&2; return 2 ;;
        esac
    done
    if [ "$_status_remote_only" -eq 0 ]; then
        _check_local_suspended
        _devices_list 0
    else
        _devices_list 1
    fi
}
# _check_local_suspended -- warn + prompt when this node is suspended.
_check_local_suspended() {
    _cls_me="$(node_alias)"
    [ -n "$_cls_me" ] || return 0
    [ -f "$NODES_DB" ] || return 0
    _cls_blk="$(blockdb_get "$NODES_DB" alias "$_cls_me")"
    [ -n "$_cls_blk" ] || return 0
    [ "$(blockdb_field "$_cls_blk" state)" = "suspended" ] || return 0
    printf '[WARN] este nodo (%s) figura como suspended en nodes.db\n' "$_cls_me" >&2
    [ -t 0 ] && [ -t 1 ] || return 0
    printf 'encender este nodo ahora? [y/N]: ' >&2
    _cls_ans=""
    read -r _cls_ans </dev/tty || _cls_ans=""
    case "$_cls_ans" in
        [yY]|[yY][eE][sS]|[sS]) _devices_set_state "$_cls_me" active resume ;;
        *) : ;;
    esac
}
