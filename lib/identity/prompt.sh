#!/bin/sh
# prompt.sh -- interactive identity prompt for this node.
# Rules: name required (no suggestion), user default u, no prose.

_prompt_self_identity() {
    [ -t 0 ] && [ -t 2 ] || return 1
    _psi_alias=""
    while [ -z "$_psi_alias" ]; do
        printf "node name: " >&2
        read -r _psi_alias </dev/tty || return 1
        case "$_psi_alias" in
            *[!a-zA-Z0-9_-]*|"")
                printf "invalid (a-z 0-9 _ -)\n" >&2; _psi_alias="" ;;
        esac
        [ "${#_psi_alias}" -le 20 ] || { printf "max 20 chars\n" >&2; _psi_alias=""; }
    done
    printf '%s\n' "$_psi_alias"
}
