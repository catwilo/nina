#!/bin/sh
# peer.sh -- single-peer SSH key installation and verification.

_do_ssh_setup() {
    _ps_alias="${1:-}"
    [ -n "$_ps_alias" ] || {
        printf '[ERROR] usage: nina ssh-setup <alias>\n' >&2
        return 1
    }

    _ps_row="$(blockdb_get "$NODES_DB" alias "$_ps_alias")"
    [ -n "$_ps_row" ] || {
        log ERROR "unknown node alias: $_ps_alias"
        return 1
    }

    _ps_ip="$(blockdb_field "$_ps_row" ip)"
    _ps_user="$(blockdb_field "$_ps_row" user)"
    _ps_port="$(blockdb_field "$_ps_row" port)"
    _ps_port="${_ps_port:-8022}"

    [ -n "$_ps_ip" ] && [ -n "$_ps_user" ] || {
        log ERROR "node $_ps_alias requires an IP address and SSH user"
        return 1
    }

    nina_ensure_local_key || return $?
    _ps_pub="$NINA_SSH_PUBLIC_KEY"
    _ps_pubcontent="$(cat "$_ps_pub")"

    log INFO "ssh-setup: $_ps_alias ($_ps_user@$_ps_ip:$_ps_port)"

    if has_cmd ssh-copy-id; then
        log INFO "installing key via ssh-copy-id"
        ssh-copy-id -F /dev/null \
            -o "IdentityFile=$NINA_SSH_PRIVATE_KEY" \
            -o IdentitiesOnly=yes \
            -p "$_ps_port" -i "$_ps_pub" "$_ps_user@$_ps_ip" || {
            log ERROR "ssh-copy-id failed"
            return 1
        }
    else
        log WARN "ssh-copy-id unavailable -- using SSH stdin fallback"
        printf '%s\n' "$_ps_pubcontent" |
            ssh -F /dev/null -i "$NINA_SSH_PRIVATE_KEY" \
                -o IdentitiesOnly=yes -p "$_ps_port" "$_ps_user@$_ps_ip" \
                'IFS= read -r pubkey || exit 1
                 mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh" &&
                 touch "$HOME/.ssh/authorized_keys" &&
                 { grep -qxF "$pubkey" "$HOME/.ssh/authorized_keys" 2>/dev/null ||
                   printf "%s\n" "$pubkey" >> "$HOME/.ssh/authorized_keys"; } &&
                 chmod 600 "$HOME/.ssh/authorized_keys"' || {
                log ERROR "manual key installation failed"
                return 1
            }
    fi

    log INFO "verifying key-based connection"
    ssh -F /dev/null -i "$NINA_SSH_PRIVATE_KEY" \
        -o IdentitiesOnly=yes -p "$_ps_port" -o BatchMode=yes -o ConnectTimeout=5 \
        "$_ps_user@$_ps_ip" true 2>/dev/null || {
        log ERROR "key installed but verification failed for $_ps_alias"
        return 1
    }
    log OK "ssh-setup complete for $_ps_alias -- key auth verified"

    if [ -t 0 ]; then
        printf 'Purge other keys from remote authorized_keys, keep only this one? [y/N] '
        _ps_confirm=""
        read -r _ps_confirm </dev/tty || _ps_confirm=""
        case "$_ps_confirm" in
            [yY]|[yY][eE][sS])
                printf '%s\n' "$_ps_pubcontent" |
                    ssh -F /dev/null -i "$NINA_SSH_PRIVATE_KEY" \
                        -o IdentitiesOnly=yes -p "$_ps_port" -o BatchMode=yes -o ConnectTimeout=5 \
                        "$_ps_user@$_ps_ip" \
                        'IFS= read -r pubkey || exit 1
                         printf "%s\n" "$pubkey" > "$HOME/.ssh/authorized_keys" &&
                         chmod 600 "$HOME/.ssh/authorized_keys"' || {
                        log ERROR "purge failed -- remote authorized_keys was not confirmed"
                        return 1
                    }
                log OK "remote authorized_keys purged"
                ;;
            *)
                log INFO "purge skipped -- remote authorized_keys unchanged"
                ;;
        esac
    fi
}
