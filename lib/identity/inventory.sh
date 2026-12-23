#!/bin/sh
# Read a consistent inventory snapshot and retain the six-field public format.

_devices_require_db() {
    if [ -f "$NODES_DB" ] && [ -r "$NODES_DB" ]; then
        return 0
    fi
    printf '[ERROR] nodes.db missing or unreadable: %s\n' "$NODES_DB" >&2
    return 1
}

_inventory_rows() {
    _inventory_mode="$1" _inventory_local="$2" _inventory_local_id="${3:-}"
    awk -v mode="$_inventory_mode" -v local_alias="$_inventory_local" \
        -v transport="${NINA_STATUS_TRANSPORT:-0}" \
        -v local_id="$_inventory_local_id" '
        BEGIN { RS = ""; FS = "\n" }
        function optional(value) { return value == "" ? "-" : value }
        {
            alias=ip=user=port=os=kind=hostkey=state=""
            for (i=1; i<=NF; i++) {
                split_at=index($i, ":")
                if (!split_at) continue
                key=substr($i, 1, split_at-1)
                value=substr($i, split_at+1)
                sub(/^[[:blank:]]+/, "", value)
                if (key == "alias") alias=value
                else if (key == "ip") ip=value
                else if (key == "user") user=value
                else if (key == "port") port=value
                else if (key == "os") os=value
                else if (key == "kind") kind=value
                else if (key == "hostkey") hostkey=value
                else if (key == "state") state=value
            }
            if (!length(alias)) next
            type=(os == "android" || os == "ios") ? "celular" : (os == "" ? "-" : "computador")
            row=alias " " optional(ip) " " optional(user) " " (port == "" ? "8022" : port) " " type " " optional(os)
            if (state == "") state="active"
            if (mode == "all") {
                print row, state
                next
            }
            if (transport == "1") row=row " " optional(kind) " " optional(hostkey)
            if (alias == local_alias) local_row=row
            else if (state == "active") peers[++count]=row
        }
        END {
            if (mode == "all") exit
            if (mode == "status") {
                if (!length(local_row)) exit 3
                if (length(local_id)) local_row=local_row " node_id=" local_id
                print local_row
            }
            for (i=1; i<=count; i++) print peers[i]
        }
    ' "$NODES_DB"
}

_devices_list() {
    _devices_require_db || return 1
    _inventory_id=""
    if [ "${2:-0}" = "1" ]; then
        _inventory_id="$(node_id)" || return 1
        [ -n "$_inventory_id" ] || return 1
    fi
    _inventory_me="$(node_alias "$_inventory_id")" || return 1
    if [ "${1:-0}" = "1" ]; then
        _inventory_rows peers "$_inventory_me"
    elif [ -z "$_inventory_me" ]; then
        printf '[ERROR] local node not registered -- run: nina self-register\n' >&2
        return 1
    else
        _inventory_rows status "$_inventory_me" "$_inventory_id" || {
            _inventory_rc=$?
            if [ "$_inventory_rc" -eq 3 ]; then
                printf '[ERROR] local node %s absent from %s\n' "$_inventory_me" "$NODES_DB" >&2
            fi
            return 1
        }
    fi
}

_devices_all() {
    _devices_require_db && _inventory_rows all ""
}
