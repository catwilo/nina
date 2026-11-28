#!/bin/sh
# keys.sh -- local SSH identity key lifecycle.

nina_ensure_local_key() {
    _nk_dir="$HOME/.ssh"
    _nk_private="$_nk_dir/id_ed25519"
    _nk_public="$_nk_private.pub"

    mkdir -p "$_nk_dir" || return 1
    chmod 700 "$_nk_dir" || return 1

    if [ ! -f "$_nk_private" ]; then
        if [ -f "$_nk_public" ]; then
            log ERROR "public key exists without its private key; refusing to replace it"
            return 1
        fi
        has_cmd ssh-keygen || {
            log ERROR "ssh-keygen is required to create the local SSH key"
            return 1
        }
        ssh-keygen -q -t ed25519 -N "" -f "$_nk_private" \
            -C "nina@$(hostname 2>/dev/null || printf 'node')" || {
            log ERROR "cannot generate local Ed25519 key"
            return 1
        }
    fi

    has_cmd ssh-keygen || {
        log ERROR "ssh-keygen is required to validate the local SSH key"
        return 1
    }
    chmod 600 "$_nk_private" || return 1

    _nk_derived="$(ssh-keygen -y -P "" -f "$_nk_private" 2>/dev/null)" || {
        log ERROR "local private key is invalid or requires a passphrase: $_nk_private"
        return 1
    }
    [ -n "$_nk_derived" ] || {
        log ERROR "could not derive public key from $_nk_private"
        return 1
    }

    if [ ! -f "$_nk_public" ] || [ "$(cat "$_nk_public")" != "$_nk_derived" ]; then
        printf '%s\n' "$_nk_derived" > "$_nk_public" || {
            log ERROR "cannot write public key: $_nk_public"
            return 1
        }
    fi
    chmod 644 "$_nk_public" || return 1

    NINA_SSH_PRIVATE_KEY="$_nk_private"
    NINA_SSH_PUBLIC_KEY="$_nk_public"
    export NINA_SSH_PRIVATE_KEY NINA_SSH_PUBLIC_KEY
}
