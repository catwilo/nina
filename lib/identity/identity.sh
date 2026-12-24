#!/bin/sh
# identity.sh -- stable per-node identity for nina.
#
# Provides a single 16-hex node-id per device, uniform across Debian, Termux,
# Arch and Windows. The id derives from a filesystem seed (NOT hardware), so a
# reinstall/format yields a new id by design.
#
# Seed resolution (first hit wins):
#   1. /etc/machine-id           -- systemd/Debian canonical id.
#   2. $STATEDIR/machine-seed    -- portable fallback; a UUID v4 generated once
#                                   and persisted (Termux/Android, Windows, Arch).
#
# The seed is never transmitted raw: node_id() emits SHA-256 truncated to 16
# hex chars (follows systemd guidance against leaking machine-id directly).
#
# Master registry ($HOME/.nina-registry/nodes.db) maps
# node-id -> canonical alias:
#   NODE_ID|ALIAS|USER|PORT
# It is the source of truth for "who is this device", independent of IP.
# The registry lives in its own git-backed repo (github.com:catwilo/nina-
# registry, cloned to $HOME/.nina-registry) so identity survives a node
# reformat/reinstall via git, independent of any single node being reachable.
# NODES_DB can still be overridden via env var for tests or alternate setups.

# _identity_load_deps -- carga las dependencias de este modulo desde LIB.
#
# Regla general del ecosistema: cada modulo debe poder sourcearse de forma
# aislada por cualquier consumidor (nina, miko, ut, ksite, ...) sin que el
# consumidor conozca el orden de carga interno de nina. Este bloque hace
# que identity.sh cumpla esa regla: si blockdb_get/blockdb_field no estan
# ya definidos (porque nina ya cargo blockdb.sh, o porque otro modulo lo
# hizo), se cargan aqui antes de que este archivo los use.
#
# Idempotente: si ya estan cargados, no hace nada.
_identity_load_deps() {
    if command -v blockdb_get >/dev/null 2>&1 && command -v blockdb_field >/dev/null 2>&1; then
        return 0
    fi
    _ild_here="$(cd "$(dirname "$0")" && pwd)"
    _ild_root="$(cd "$_ild_here/../.." && pwd)"
    for _ild_cand in \
        "$_ild_root/lib/core/blockdb.sh" \
        "$HOME/.local/share/nina/lib/core/blockdb.sh" \
        "$HOME/unix-toolkit-tools/nina/lib/core/blockdb.sh"
    do
        if [ -f "$_ild_cand" ]; then
            # shellcheck source=/dev/null
            . "$_ild_cand"
            return 0
        fi
    done
    printf '[WARN] identity.sh: blockdb.sh no encontrado, node_alias() puede fallar\n' >&2
    return 0
}
_identity_load_deps

# _identity_statedir_candidates -- all plausible state dirs, most specific first.
# nina/state is the canonical state location. $BASE stays as an override so
# tests and non-standard deployments can point elsewhere.
_identity_statedir_candidates() {
    if [ -n "${BASE:-}" ] && [ -d "$BASE/state" ]; then
        printf '%s\n' "$BASE/state"
    fi
    printf '%s\n' "$HOME/.local/share/nina/state"
}

# _identity_statedir -- resolve the state dir consistently with the rest of nina.
# Returns the first candidate that exists, or the canonical default.
_identity_statedir() {
    _isc_first=""
    _isc_found=""
    for _isc_c in $(_identity_statedir_candidates); do
        [ -n "$_isc_first" ] || _isc_first="$_isc_c"
        if [ -d "$_isc_c" ]; then
            _isc_found="$_isc_c"
            break
        fi
    done
    printf '%s\n' "${_isc_found:-$_isc_first}"
}

# _node_config_load -- prints "ALIAS|USER|PORT" from the local cache file,
# or nothing if absent/empty. Tries every state dir candidate so a node
# whose cache lives in a legacy path still resolves its own alias.
_node_config_load() {
    for _ncl_dir in $(_identity_statedir_candidates); do
        _ncl_file="$_ncl_dir/node-config"
        [ -s "$_ncl_file" ] || continue
        head -n1 "$_ncl_file" 2>/dev/null
        return 0
    done
    return 0
}

# _identity_registry_default -- default path for the git-backed registry repo.
_identity_registry_default() {
    printf '%s\n' "$HOME/.nina-registry/nodes.db"
}

NODES_DB="${NODES_DB:-$(_identity_registry_default)}"
MACHINE_SEED="${MACHINE_SEED:-$(_identity_statedir)/machine-seed}"

# NODE_CONFIG -- local per-node cache (offline-first). Not git-backed: this
# is the node's own copy of its alias/user/port, so a node with no network
# access to the master registry (or a fresh clone not yet pulled) still
# knows who it is. Master registry (NODES_DB) remains source of truth
# whenever reachable; this file is the fallback, and is kept in sync with
# it on every successful node_alias_set() (miko-task nina#295).
NODE_CONFIG="${NODE_CONFIG:-$(_identity_statedir)/node-config}"

nina_node_prefix() {
    nina_node_prefix_ensure
}


# _node_config_save ALIAS USER PORT -- writes the local cache file via
# mkit's atomic flow. Best-effort: a failure here does not block the
# master-registry write, only the local offline fallback.
_node_config_save() {
    _ncs_alias="$1"; _ncs_user="$2"; _ncs_port="$3"; _ncs_os="$4"; _ncs_kind="$5"; _ncs_root="$6"
    [ -n "$_ncs_alias" ] && [ -n "$_ncs_user" ] && [ -n "$_ncs_port" ] && [ -n "$_ncs_os" ] && [ -n "$_ncs_kind" ] && [ -n "$_ncs_root" ] || {
        printf '[ERROR] _node_config_save: alias, user, port, os, kind and root are required\n' >&2
        return 1
    }
    _ncs_dir="$(dirname "$NODE_CONFIG")"
    mkdir -p "$_ncs_dir" 2>/dev/null || true
    _ncs_tmp="$(mktemp "${TMPDIR:-/tmp}/node-config.XXXXXX")"
    printf '%s|%s|%s|%s|%s|%s\n' "$_ncs_alias" "$_ncs_user" "$_ncs_port" "$_ncs_os" "$_ncs_kind" "$_ncs_root" > "$_ncs_tmp"
    mkit write "$NODE_CONFIG" "$_ncs_tmp" || {
        rm -f "$_ncs_tmp"
        printf '[ERROR] _node_config_save: mkit write failed\n' >&2
        return 1
    }
}

# _identity_registry_warn_once -- if NODES_DB points at the default
# git-backed path but that repo is not cloned on this node, warn once to
# stderr (not on every node_alias()/node_registry_row() call, which happens
# frequently and would be noisy). Silent no-op once the repo exists, or when
# NODES_DB was overridden away from the default (caller's responsibility).
_IDENTITY_REGISTRY_WARNED="${_IDENTITY_REGISTRY_WARNED:-0}"
_identity_registry_warn_once() {
    [ "$_IDENTITY_REGISTRY_WARNED" = "1" ] && return 0
    [ "$NODES_DB" = "$(_identity_registry_default)" ] || return 0
    [ -d "$HOME/.nina-registry/.git" ] && return 0
    printf '[WARN] registry repo not found at %s -- clone it: git clone git@github.com:catwilo/nina-registry.git %s\n' \
        "$HOME/.nina-registry" "$HOME/.nina-registry" >&2
    _IDENTITY_REGISTRY_WARNED=1
}

# _gen_uuid_from_urandom -- emit a UUID v4 using the system random source.
_gen_uuid_from_urandom() {
    command -v od >/dev/null 2>&1 || return 1
    [ -r /dev/urandom ] || return 1

    _uuid_hex="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || return 1
    [ "${#_uuid_hex}" -eq 32 ] || return 1
    case "$_uuid_hex" in
        *[!0123456789abcdef]*) return 1 ;;
    esac

    printf '%s\n' "$_uuid_hex" | awk '{
        n = index("0123456789abcdef", substr($0, 17, 1)) - 1
        variant = substr("89ab", int(n / 4) + 1, 1)
        printf "%s-%s-4%s-%s%s-%s\n",
            substr($0, 1, 8),
            substr($0, 9, 4),
            substr($0, 14, 3),
            variant,
            substr($0, 18, 3),
            substr($0, 21, 12)
    }'
}

# _gen_uuid -- emit a fresh UUID v4 from the most portable source available.
_gen_uuid() {
    if [ -r /proc/sys/kernel/random/uuid ]; then
        cat /proc/sys/kernel/random/uuid
    elif command -v uuidgen >/dev/null 2>&1; then
        uuidgen
    else
        _gen_uuid_from_urandom
    fi
}

# _machine_seed -- return the raw seed string, creating the portable one if needed.
_machine_seed() {
    if [ -s /etc/machine-id ] && [ -r /etc/machine-id ]; then
        cat /etc/machine-id
        return $?
    fi
    if [ ! -s "$MACHINE_SEED" ]; then
        _ms_dir="$(dirname "$MACHINE_SEED")"
        mkdir -p "$_ms_dir" || return 1
        _ms_seed="$(_gen_uuid)" || return 1
        [ -n "$_ms_seed" ] || return 1
        _ms_tmp="$(mktemp "$_ms_dir/machine-seed.XXXXXX")" || return 1
        if ! printf '%s\n' "$_ms_seed" > "$_ms_tmp"; then
            rm -f "$_ms_tmp"
            return 1
        fi
        if ! ln "$_ms_tmp" "$MACHINE_SEED"; then
            [ -s "$MACHINE_SEED" ] || { rm -f "$_ms_tmp"; return 1; }
        fi
        rm -f "$_ms_tmp"
    fi
    cat "$MACHINE_SEED" 2>/dev/null
}

# _sha256 -- portable sha256, prints only the hex digest.
_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 | awk '{print $NF}'
    else
        return 1
    fi
}

# _local_ips -- every IPv4 address bound to this device (one per line).
# Used to guarantee distribution never targets the local machine, regardless
# of whether MY_IP is exported (e.g. when ndevs runs outside a nina scan).
_local_ips() {
    # ifconfig with NO arguments is the only enumeration that works on Termux/
    # Android without root (ip -4 addr show / /proc/net/dev are permission-denied).
    # IPs are read live every call so a dynamic, router-assigned address is
    # always current -- we never pin an IP.
    if command -v ifconfig >/dev/null 2>&1; then
        ifconfig 2>/dev/null | awk '/inet /{for(i=1;i<=NF;i++) if($i=="inet"){v=$(i+1); sub(/^addr:/,"",v); print v}}'
    elif command -v ip >/dev/null 2>&1; then
        ip -4 addr show 2>/dev/null | awk '/inet /{split($2,a,"/");print a[1]}'
    fi
    printf '127.0.0.1\n'
}


# Select one distinct IPv4 address in the shared CGNAT range.
_tailscale_unique_ip() {
    awk -F. '
        NF == 4 && $1 == 100 && $2 ~ /^[0-9]+$/ &&
        $2 >= 64 && $2 <= 127 && $3 ~ /^[0-9]+$/ &&
        $3 <= 255 && $4 ~ /^[0-9]+$/ && $4 <= 255 {
            if (!seen[$0]++) { count++; address=$0 }
        }
        END { if (count == 1) print address; else if (count > 1) exit 1 }
    '
}

# Prefer the Tailscale CLI. Reject ambiguous VPN addresses on fallback.
detect_tailscale_ip() {
    if command -v tailscale >/dev/null 2>&1; then
        _ts_output="$(tailscale ip -4)" || return 1
        printf '%s\n' "$_ts_output" | _tailscale_unique_ip
        return $?
    fi
    _ts_os="$(detect_os)"
    case "$_ts_os" in
        android|ios|macos) _ts_pattern='^(tun|utun|tailscale)[0-9]+$' ;;
        *) _ts_pattern='^tailscale[0-9]+$' ;;
    esac
    if command -v ip >/dev/null 2>&1 && [ "$_ts_os" != android ] && [ "$_ts_os" != ios ]; then
        if _ts_output="$(ip -4 -o addr show)"; then
            _ts_candidates="$(printf '%s\n' "$_ts_output" | awk -v pattern="$_ts_pattern" '$2 ~ pattern {split($4,a,"/"); print a[1]}')"
            if [ -n "$_ts_candidates" ]; then
                printf '%s\n' "$_ts_candidates" | _tailscale_unique_ip
                return $?
            fi
        fi
    fi
    if command -v ifconfig >/dev/null 2>&1; then
        _ts_output="$(ifconfig)" || return 1
        printf '%s\n' "$_ts_output" | awk -v pattern="$_ts_pattern" '
            /^[^[:space:]]/ { iface=$1; sub(/:$/, "", iface) }
            iface ~ pattern {
                for (i=1; i<NF; i++) if ($i == "inet") {
                    address=$(i+1); sub(/^addr:/,"",address); print address
                }
            }
        ' | _tailscale_unique_ip
    fi
}


# is_local_ip IP -- return 0 if IP belongs to this device (or is loopback).
# _own_devices_ip -- the IP bound to THIS node's canonical alias in nodes.db.
# This is "me" by definition even if the interface that had it is now down
# (IPs are dynamic/router-assigned), so it complements live ifconfig lookup.
_own_devices_ip() {
    _oda="$(node_alias 2>/dev/null)"
    [ -n "$_oda" ] || return 0
    _odb="$NODES_DB"
    [ -f "$_odb" ] || return 0
    _blk="$(blockdb_get "$_odb" alias "$_oda")"
    [ -n "$_blk" ] || return 0
    blockdb_field "$_blk" ip
}

is_local_ip() {
    _q="$1"
    [ -n "$_q" ] || return 1
    case "$_q" in 127.*|localhost) return 0 ;; esac
    [ -n "${MY_IP:-}" ] && [ "$_q" = "$MY_IP" ] && return 0
    # the IP of our own canonical row is always us (survives interface down)
    [ "$_q" = "$(_own_devices_ip)" ] && return 0
    _local_ips | grep -qxF "$_q"
}

# node_id -- the canonical 16-hex identifier for this device.
node_id() {
    _id_seed="$(_machine_seed && printf .)" || return 1
    _id_seed="${_id_seed%.}"
    [ -n "$_id_seed" ] || return 1
    _id_digest="$(printf '%s' "$_id_seed" | _sha256)" || _id_digest=""
    _id_canonical=""
    case "$_id_digest" in
        *[!0-9a-f]*|'') ;;
        *) [ "${#_id_digest}" -eq 64 ] && _id_canonical="$(printf '%s' "$_id_digest" | cut -c1-16)" ;;
    esac
    # Keep historical registered checksum IDs stable. New nodes require SHA-256.
    if [ -f "$NODES_DB" ]; then
        if [ -n "$_id_canonical" ] && [ -n "$(blockdb_get "$NODES_DB" node_id "$_id_canonical")" ]; then
            printf '%s\n' "$_id_canonical"
            return 0
        fi
        if command -v cksum >/dev/null 2>&1; then
            _id_legacy="$(printf '%s' "$_id_seed" | cksum | awk '{printf "%08x%08x\n",$1,$2}')"
            if [ -n "$_id_legacy" ] && [ -n "$(blockdb_get "$NODES_DB" node_id "$_id_legacy")" ]; then
                printf '%s\n' "$_id_legacy"
                return 0
            fi
        fi
    fi
    [ -n "$_id_canonical" ] || { printf '[ERROR] SHA-256 unavailable for node identity\n' >&2; return 1; }
    printf '%s\n' "$_id_canonical"
}

# detect_os -- best-effort OS slug for this node.
detect_os() {
    case "${PREFIX:-}" in
        */com.termux/*) printf 'android'; return 0 ;;
    esac
    case "$(uname -s 2>/dev/null)" in
        Darwin) printf 'macos'; return 0 ;;
    esac
    if [ -f /etc/arch-release ]; then
        printf 'arch'
    elif [ -f /etc/debian_version ]; then
        printf 'debian'
    else
        printf 'linux'
    fi
}

# detect_kind -- best-effort device kind slug for this node.
detect_kind() {
    case "$(detect_os)" in
        android|ios) printf 'phone' ;;
        *) printf 'laptop' ;;
    esac
}

node_alias() {
    _identity_registry_warn_once
    _nid="${1:-}"
    [ -n "$_nid" ] || _nid="$(node_id)" || return 1
    if [ -f "$NODES_DB" ]; then
        _blk="$(blockdb_get "$NODES_DB" node_id "$_nid")"
        if [ -n "$_blk" ]; then
            _na="$(blockdb_field "$_blk" alias)"
            [ -n "$_na" ] && { printf '%s\n' "$_na"; return 0; }
        fi
    fi
    # Offline-first fallback: the registry has no row for this node_id
    # (drift, fresh clone, no network). Fall back to the local cache
    # written by node_alias_set(), which is the node own copy of
    # alias/user/port (see NODE_CONFIG comment above).
    [ "$_nid" = "$(node_id)" ] || return 0
    _ncl="$(_node_config_load)"
    [ -n "$_ncl" ] || return 0
    printf '%s\n' "${_ncl%%|*}"
}

# node_registry_row -- full registry row for this node, or empty.
node_registry_row() {
    _identity_registry_warn_once
    _nid="$(node_id)" || return 1
    [ -f "$NODES_DB" ] || return 0
    blockdb_get "$NODES_DB" node_id "$_nid"
}
