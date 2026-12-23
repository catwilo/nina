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
        -h|--help) _devices_usage; return 0 ;;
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
Gestiona el inventario de nina. Confirma las huellas SSH por un canal independiente.
Sin subcomando, muestra este nodo y los pares activos.

  nina devices hostkey-accept <alias> <huella-SHA256>   Acepta una huella confirmada
  nina devices hostkey-refresh                          Compara huellas SSH
  nina devices registry-set <id> <alias> [user] [port] [os] [kind] [root]
                                                        Actualiza una identidad
  nina devices node-add <id> <alias> <user> <port> <os> <kind> <root>
                                                        Registra una identidad
  nina devices node-set <alias> [user] [port] [os] [kind] [root]
                                                        Define la identidad local
  nina devices remove <alias> [alias...]                 Elimina registros
  nina devices rename <anterior> <nuevo>                 Cambia un alias
  nina devices update-ip <alias> <direccion>             Cambia una direccion
  nina devices suspend <alias>                           Excluye el nodo del fan-out
  nina devices resume <alias>                            Incluye el nodo otra vez
  nina devices edit <alias>                              Edita un nodo en terminal
  nina devices add <alias> <direccion> <user> [port]     Agrega un nodo
  nina devices refresh-ips                              Consulta Tailscale
  nina devices all                                      Lista todos los estados
  nina devices list                                     Lista nodos activos y el local
USAGE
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
            [ -n "$_ts_json" ] || continue
            _new_ip="$(printf '%s' "$_ts_json" |
                jq -r --arg h "$_alias" \
                    '[.Peer // {} | .[] | select(.HostName == $h)] |
                     if length == 1 then .[0].TailscaleIPs[0] // empty else empty end' \
                    2>/dev/null || true)"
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
        return 1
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
        return 1
    fi
}

_devices_registry_set() {
    [ $# -ge 2 ] || { printf 'usage: nina devices registry-set <node-id> <alias> [user] [port] [os] [kind] [root]\n' >&2; exit 1; }
    _nid="$1"; _alias="$2"; _user="${3:-u}"; _port="${4:-8022}"; _os="${5:-linux}"; _kind="${6:-laptop}"; _root="${7:-no}"
    if _registry_write "$_nid" "$_alias" "$_user" "$_port" "$_os" "$_kind" "$_root"; then
        log OK "registry updated: $_alias ($_nid)"
    else
        log WARN "registry update failed: $_alias ($_nid)"
        return 1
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

        _discovered="$(_get_host_key_fingerprint "$_ip" "$_port" "$_stored" 2>/dev/null || true)"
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
    _status_remote_only=0 _status_with_id=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --remote-only) _status_remote_only=1; shift ;;
            --with-id) _status_with_id=1; shift ;;
            -h|--help)
                cat <<'USAGE'
Emite alias, host, usuario, puerto, tipo y SO. El nodo local va primero.
Para ver los nodos suspendidos, usa nina devices all.

usage: nina status [--remote-only|--with-id]

  nina status --remote-only   Lista solo pares activos
  nina status                 Lista el nodo local y los pares activos
  nina status --with-id       Agrega node_id=<ID> a la fila local
USAGE
                return 0 ;;
            *) printf '[ERROR] nina status: unknown argument: %s\n' "$1" >&2; return 2 ;;
        esac
    done
    if [ "$_status_remote_only" -eq 1 ] && [ "$_status_with_id" -eq 1 ]; then
        printf '[ERROR] --with-id requires the local row\n' >&2
        return 2
    fi
    if [ "$_status_remote_only" -eq 0 ]; then
        _devices_list 0 "$_status_with_id"
    else
        _devices_list 1
    fi
}
