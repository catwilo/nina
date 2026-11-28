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
# nina/state is the canonical state location. Legacy $NOEMAP_DATA and $BASE
# stay as overrides so tests and non-standard deployments can point elsewhere.
_identity_statedir_candidates() {
    if [ -n "${NOEMAP_DATA:-}" ] && [ -d "$NOEMAP_DATA" ]; then
        printf '%s\n' "$NOEMAP_DATA/state"
    fi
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
    if [ -r /etc/machine-id ]; then
        cat /etc/machine-id
        return 0
    fi
    if [ ! -s "$MACHINE_SEED" ]; then
        _ms_dir="$(dirname "$MACHINE_SEED")"
        mkdir -p "$_ms_dir" 2>/dev/null || true
        _gen_uuid > "$MACHINE_SEED" 2>/dev/null || true
        chmod 600 "$MACHINE_SEED" 2>/dev/null || true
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
        cksum | awk '{printf "%08x%08x\n",$1,$2}'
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


# detect_tailscale_ip -- print this node's 100.* tailscale IP, or empty.
#
# Technique depends on the OS. The 100.64.0.0/10 CGNAT range is used
# exclusively by Tailscale; no other legitimate network can produce it,
# so matching "inet 100." is safe.
#
#   Android/Termux:   `ifconfig` only. Android hides VPN interfaces from
#                     unprivileged processes through every other path
#                     (`ip addr`, `tailscale ip` when the CLI is absent),
#                     but the toybox ifconfig enumerates tun1/tun0 live.
#                     This is the one technique that works on a phone
#                     without root.
#   Linux/Debian/macOS: `tailscale ip -4` (authoritative when the CLI is
#                     installed) -> `ip -4 -o addr show` -> `ifconfig`
#                     (last resort for hosts without iproute2).
detect_tailscale_ip() {
    _ts_ip=""
    _ts_os="$(detect_os 2>/dev/null || printf 'linux')"
    case "$_ts_os" in
        android|ios)
            if command -v ifconfig >/dev/null 2>&1; then
                _ts_ip="$(ifconfig 2>/dev/null | awk '/inet 100\./ {print $2; exit}')"
            fi
            ;;
        *)
            if command -v tailscale >/dev/null 2>&1; then
                _ts_ip="$(tailscale ip -4 2>/dev/null | awk 'NR==1 && /^100\./ {print; exit}')"
            fi
            if [ -z "$_ts_ip" ] && command -v ip >/dev/null 2>&1; then
                _ts_ip="$(ip -4 -o addr show 2>/dev/null | awk '$4 ~ /^100\./ {split($4,a,"/"); print a[1]; exit}')"
            fi
            if [ -z "$_ts_ip" ] && command -v ifconfig >/dev/null 2>&1; then
                _ts_ip="$(ifconfig 2>/dev/null | awk '/inet 100\./ {print $2; exit}')"
            fi
            ;;
    esac
    case "$_ts_ip" in
        100.*) printf '%s\n' "$_ts_ip" ;;
        *) printf '' ;;
    esac
}


# is_local_ip IP -- return 0 if IP belongs to this device (or is loopback).
# _own_devices_ip -- the IP bound to THIS node's canonical alias in devices.db.
# This is "me" by definition even if the interface that had it is now down
# (IPs are dynamic/router-assigned), so it complements live ifconfig lookup.
_own_devices_ip() {
    _oda="$(node_alias 2>/dev/null)"
    [ -n "$_oda" ] || return 0
    _odb="$(_identity_statedir)/devices.db"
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
    _machine_seed | _sha256 | cut -c1-16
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

# platform_type OS -- derive display type (celular/computador) from os slug.
platform_type() {
    # Empty os means "unknown", not "computer": report "-" so callers do not
    # display a lie. Only android/ios are phones; anything else with a known
    # os is a computer.
    case "${1:-}" in
        "")          printf '-' ;;
        android|ios) printf 'celular' ;;
        *)           printf 'computador' ;;
    esac
}

node_alias() {
    _identity_registry_warn_once
    _nid="$(node_id)"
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
    _ncl="$(_node_config_load)"
    [ -n "$_ncl" ] || return 0
    printf '%s\n' "${_ncl%%|*}"
}

# node_registry_row -- full registry row for this node, or empty.
node_registry_row() {
    _identity_registry_warn_once
    _nid="$(node_id)"
    [ -f "$NODES_DB" ] || return 0
    blockdb_get "$NODES_DB" node_id "$_nid"
}

# _registry_write NODE_ID ALIAS USER PORT PLATFORM -- single source of truth for
# writing any row in nodes.db: this node's own identity or another
# node's, by explicit node-id. Fails (return 1, writes nothing) if ALIAS
# is already taken by a DIFFERENT node_id. Hostkey resolution: if NODE_ID
# is this machine's own node_id, scans its local sshd (127.0.0.1:PORT,
# no auth); otherwise preserves whatever hostkey the row already had
# (never guessable for a remote node without SSH auth to it).
# On success: writes NODES_DB via mkit's atomic flow, then commits and
# pushes the registry repo (fixed branch chore/registry-<node-id>,
# ff-only merge -- fails loud instead of a silent merge commit on
# divergence), then distributes to every reachable node.
# Fix nina#407: the working-tree branch is created and rebased onto
# origin/main FIRST, before mkit write ever touches nodes.db, so the
# later 'git pull --rebase' never runs against a dirty tree.
