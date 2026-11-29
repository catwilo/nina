#!/bin/sh
# github_key.sh -- reconciliacion de la clave publica del nodo con
# la cuenta de GitHub.
#
# RESPONSABILIDAD UNICA: determinar si la clave publica local del nodo
# esta autorizada en la cuenta de GitHub del usuario, y (con --add)
# autorizarla. Resuelve el caso de un nodo cuyo ~/.tasks apunta a
# git@github.com: sin clave valida: todo pull/push falla con
# "Permission denied (publickey)".
#
# La comparacion usa el cuerpo base64 de la clave, no un fingerprint:
# `gh ssh-key list` imprime titulo / tipo / base64 / fecha / id / uso,
# y no incluye SHA256 en ningun lado. Buscar el base64 en la salida es
# robusto a cambios de orden de columnas.
#
# API publica:
#   _do_github_key [--check|--add]
#     --check (default): reporta si la clave esta autorizada. Exit 0 si
#              si, 1 si no, sin tocar GitHub.
#     --add:            autoriza la clave via `gh ssh-key add` y
#                       re-verifica. Idempotente.
#
# Requires: keys.sh (nina_ensure_local_key), util.sh (has_cmd, log).

# _gk_key_body <public_key_path> -- cuerpo base64 de la clave publica.
# El archivo tiene la forma "ssh-ed25519 AAAA... comentario"; el
# segundo campo es lo que aparece en `gh ssh-key list`.
_gk_key_body() {
    _gkb_keyfile="$1"
    [ -f "$_gkb_keyfile" ] || return 1
    awk 'NF >= 2 {print $2; exit}' "$_gkb_keyfile"
}

# _gk_authorized <body> -- true si el cuerpo base64 aparece en la lista
# de claves autorizadas de GitHub.
_gk_authorized() {
    _gka_body="$1"
    [ -n "$_gka_body" ] || return 1
    gh ssh-key list 2>/dev/null | grep -qF "$_gka_body"
}

# _do_github_key [--check|--add] -- ver / autorizar la clave del nodo.
_do_github_key() {
    _gk_mode="check"
    for _gk_arg in "$@"; do
        case "$_gk_arg" in
            --check) _gk_mode="check" ;;
            --add)   _gk_mode="add" ;;
            *) log ERROR "github-key: unknown option: $_gk_arg"; return 1 ;;
        esac
    done

    has_cmd gh || { log ERROR "gh is required (install gh, then: gh auth login)"; return 1; }
    gh auth status >/dev/null 2>&1 || { log ERROR "gh not authenticated -- run: gh auth login"; return 1; }

    nina_ensure_local_key || return 1
    _gk_body="$(_gk_key_body "$NINA_SSH_PUBLIC_KEY")"
    [ -n "$_gk_body" ] || { log ERROR "cannot read key body from $NINA_SSH_PUBLIC_KEY"; return 1; }

    if _gk_authorized "$_gk_body"; then
        log OK "github-key: node key already authorized"
        return 0
    fi

    if [ "$_gk_mode" = "check" ]; then
        log INFO "github-key: node key NOT authorized on GitHub"
        log INFO "  fix: nina github-key --add"
        return 1
    fi

    _gk_title="$(hostname 2>/dev/null || printf 'nina-node')"
    log INFO "github-key: adding node key to GitHub as '$_gk_title'..."
    if gh ssh-key add "$NINA_SSH_PUBLIC_KEY" --title "$_gk_title" >/dev/null 2>&1; then
        if _gk_authorized "$_gk_body"; then
            log OK "github-key: node key authorized"
            return 0
        fi
        log ERROR "github-key: key added but not visible in gh ssh-key list"
        return 1
    fi
    log ERROR "github-key: gh ssh-key add failed -- the key may already exist with another title"
    return 1
}
