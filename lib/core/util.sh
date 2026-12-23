#!/bin/sh
# util.sh -- logging, command checks, session temp, atomic write, dirs, env.

log() {
    _lvl="$1"; shift; _msg="$*"
    _ts="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '?')"
    printf '[%s] %s\n' "$_lvl" "$_msg" >&2
    if [ -n "${BASE:-}" ]; then
        _log="${BASE}/logs/nina.log"
        _log_size=0
        if [ -f "$_log" ]; then _log_size="$(wc -c < "$_log" 2>/dev/null || printf '0')"; fi
        if [ "$_log_size" -gt 204800 ]; then mv -f "$_log" "${_log}.1" 2>/dev/null || true; fi
        printf '%s [%s] %s\n' "$_ts" "$_lvl" "$_msg" >> "$_log" 2>/dev/null || true
    fi
}

# Color section headings and commands only on a terminal; keep piped help plain.
nina_help() {
    if [ ! -t 1 ] || [ -n "${NO_COLOR:-}" ]; then
        cat
        return
    fi
    _help_reset="$(printf '\033[0m')"
    _help_group=''
    while IFS= read -r _help_line || [ -n "$_help_line" ]; do
        case "$_help_line" in
            INVENTARIO|IDENTIDAD) _help_group="$(printf '\033[1;35m')" ;;
            CONFIGURACIÓN) _help_group="$(printf '\033[1;38;5;208m')" ;;
            GESTIÓN|ACCESO) _help_group="$(printf '\033[1;34m')" ;;
            USO\ DIARIO) _help_group="$(printf '\033[1;36m')" ;;
        esac
        case "$_help_line" in
            INVENTARIO|CONFIGURACIÓN|IDENTIDAD|GESTIÓN|ACCESO|USO\ DIARIO|'  nina'*)
                printf '%s%s%s\n' "$_help_group" "$_help_line" "$_help_reset" ;;
            *) printf '%s\n' "$_help_line" ;;
        esac
    done
}

has_cmd() { command -v "$1" >/dev/null 2>&1; }

require_cmd() {
    has_cmd "$1" || { log ERROR "missing hard dependency: $1"; exit 1; }
}

SESSION_TMP_DIR=""

init_session() {
    if [ -n "$SESSION_TMP_DIR" ] && [ -d "$SESSION_TMP_DIR" ]; then return 0; fi
    SESSION_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nina.XXXXXX")" || {
        log ERROR "cannot create session temp dir"; exit 1
    }
    trap 'cleanup_session' EXIT
    trap 'cleanup_session; trap - INT;  kill -INT  "$$"' INT
    trap 'cleanup_session; trap - TERM; kill -TERM "$$"' TERM
}

cleanup_session() {
    if [ -n "$SESSION_TMP_DIR" ] && [ -d "$SESSION_TMP_DIR" ]; then rm -rf "$SESSION_TMP_DIR"; fi
    SESSION_TMP_DIR=""
}

session_tmp() { printf '%s/%s\n' "$SESSION_TMP_DIR" "${1:-tmp}"; }


ensure_dirs() {
    mkdir -p "$BASE/state" "$BASE/logs" "$BASE/config" "$BASE/tmp"
}

