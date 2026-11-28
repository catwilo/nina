#!/bin/sh
# ssh_bootstrap.sh -- distribute SSH pubkey to every registered tailscale peer.
#
# Dependencies are loaded centrally by bin/_bootstrap.

# _sb_clean_pubkey -- stdin: text that may carry the render prefix nya
# adds to captured lines ("[alias] "). stdout: the first line that is a
# valid ssh public key, prefix removed. Returns 1 when there is none.
_sb_clean_pubkey() {
    _scp_tmp="$(mktemp "${TMPDIR:-/tmp}/nina-pub.XXXXXX")" || return 1
    sed 's/^\[[^]]*\] //' | grep -m1 -E '^(ssh-[a-z0-9]+|ecdsa-sha2-[a-z0-9]+|sk-[a-z0-9@.-]+) [A-Za-z0-9+/=]{16,}( .*)?$' > "$_scp_tmp"
    if [ -s "$_scp_tmp" ] && ssh-keygen -lf "$_scp_tmp" >/dev/null 2>&1; then
        cat "$_scp_tmp"
        rm -f "$_scp_tmp"
        return 0
    fi
    rm -f "$_scp_tmp"
    return 1
}

ssh_key_bootstrap() {
    nina_ensure_local_key || return $?
    _key="$NINA_SSH_PRIVATE_KEY"
    _pub="$NINA_SSH_PUBLIC_KEY"

    _db="$NODES_DB"
    [ -f "$_db" ] && [ -s "$_db" ] || { log INFO "no peers registered"; return 0; }
    has_cmd nya || { log INFO "nya unavailable"; return 0; }

    _pubdata="$(cat "$_pub")"
    _my_alias="$(node_alias 2>/dev/null || true)"
    _aliases="$(awk '
        BEGIN { RS=""; FS="\n" }
        {
            for (i = 1; i <= NF; i++) {
                colon = index($i, ":")
                if (colon == 0) continue
                fk = substr($i, 1, colon - 1)
                if (fk == "alias") { print substr($i, colon + 2); break }
            }
        }
    ' "$_db")"

    # Fan-out paralelo por peer: cada worker maneja un nodo (probe TCP,
    # append del pubkey local, fetch del pubkey remoto) y escribe un
    # archivo de resultado por peer. El padre agrega los resultados en
    # orden estable. El append al authorized_keys LOCAL se hace en el
    # padre (despues del wait) porque workers concurrentes competirian
    # por el mismo archivo sin lock.
    _sig_dir="$(mktemp -d "${TMPDIR:-/tmp}/nina-bootstrap.XXXXXX")"
    _remote_pubs_dir="$_sig_dir/pubs"
    mkdir -p "$_remote_pubs_dir"
    printf '%s\n' "$_aliases" > "$_sig_dir/aliases"

    _pids=""
    while IFS= read -r _ka; do
        [ -n "$_ka" ] || continue
        [ "$_ka" = "$_my_alias" ] && continue
        _ka_blk="$(blockdb_get "$_db" alias "$_ka")"
        [ -n "$_ka_blk" ] || continue
        _ka_st="$(blockdb_field "$_ka_blk" state)"; _ka_st="${_ka_st:-active}"
        [ "$_ka_st" = "active" ] || continue
        _ka_ip="$(blockdb_field "$_ka_blk" ip 2>/dev/null || true)"
        _ka_port="$(blockdb_field "$_ka_blk" port 2>/dev/null || true)"
        [ -n "$_ka_port" ] || _ka_port=22
        _ka_user="$(blockdb_field "$_ka_blk" user 2>/dev/null || true)"
        [ -n "$_ka_user" ] || _ka_user=u
        _rc_file="$_sig_dir/$_ka.rc"
        _pub_file="$_remote_pubs_dir/$_ka.pub"

        (
            if [ -z "$_ka_ip" ] || ! reachable_ssh "$_ka_ip" "$_ka_port"; then
                printf 'unreachable\t%s\t%s\t%s\t%s\n' "$_ka" "$_ka_ip" "$_ka_port" "$_ka_user" > "$_rc_file"
                exit 0
            fi
            if nya "$_ka" "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && grep -qxF '$_pubdata' ~/.ssh/authorized_keys || printf '%s\n' '$_pubdata' >> ~/.ssh/authorized_keys" </dev/null >/dev/null 2>&1; then
                _remote_pub="$(nya "$_ka" 'cat ~/.ssh/id_ed25519.pub 2>/dev/null' </dev/null 2>/dev/null | _sb_clean_pubkey || true)"
                if [ -n "$_remote_pub" ]; then
                    printf '%s\n' "$_remote_pub" > "$_pub_file"
                    printf 'ok\t%s\n' "$_ka" > "$_rc_file"
                else
                    printf 'ok-no-pub\t%s\n' "$_ka" > "$_rc_file"
                fi
            else
                printf 'auth-failed\t%s\t%s\t%s\t%s\n' "$_ka" "$_ka_ip" "$_ka_port" "$_ka_user" > "$_rc_file"
            fi
        ) &
        _pids="$_pids $!"
    done < "$_sig_dir/aliases"

    for _p in $_pids; do
        wait "$_p" || true
    done

    # Agregar resultados en orden estable (alfabetico por alias).
    _sb_tty=0
    if [ -t 0 ] && [ -t 1 ]; then _sb_tty=1; fi
    # find|sort a archivo: <(...) es bash-only, el modulo corre bajo sh.
    find "$_sig_dir" -maxdepth 1 -name '*.rc' -print | sort > "$_sig_dir/rc-list"
    while IFS= read -r _rc; do
        [ -f "$_rc" ] || continue
        _tab="$(printf "\t")"
        IFS="$_tab" read -r _st _a _ip _port _user < "$_rc"
        case "$_st" in
            ok)
                log OK "key ensured on $_a"
                _pf="$_remote_pubs_dir/$_a.pub"
                if [ -s "$_pf" ]; then
                    mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys
                    if _rp="$(_sb_clean_pubkey < "$_pf")"; then
                        grep -qxF "$_rp" ~/.ssh/authorized_keys 2>/dev/null || printf '%s\n' "$_rp" >> ~/.ssh/authorized_keys
                        log OK "remote key from $_a installed locally"
                    else
                        log WARN "remote key from $_a is not a valid public key, not installed"
                    fi
                fi
                ;;
            ok-no-pub)
                log OK "key ensured on $_a"
                ;;
            auth-failed)
                log WARN "peer $_a reachable but key auth failed -- prompting for password"
                if [ "$_sb_tty" -eq 1 ]; then
                    printf 'inject pubkey into %s now? [y/N] ' "$_a" >&2
                    _sc_ans=""
                    read -r _sc_ans </dev/tty || _sc_ans=""
                    case "$_sc_ans" in
                        [yY]|[yY][eE][sS])
                            if ssh -p "${_port:-8022}" -o StrictHostKeyChecking=accept-new "${_user:-u}@${_ip}" \
                                "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && grep -qxF '$_pubdata' ~/.ssh/authorized_keys || printf '%s\n' '$_pubdata' >> ~/.ssh/authorized_keys" </dev/tty \
                                && ssh -p "${_port:-8022}" -o BatchMode=yes -o ConnectTimeout=5 "${_user:-u}@${_ip}" true </dev/null >/dev/null 2>&1; then
                                log OK "key installed on $_a (verified with BatchMode)"
                            else
                                log WARN "key injection did not leave key auth working for $_a"
                            fi
                            ;;
                        *) log INFO "pubkey injection skipped for $_a" ;;
                    esac
                fi
                ;;
            unreachable)
                log WARN "peer $_a unreachable (${_ip}:${_port})"
                ;;
        esac
    done < "$_sig_dir/rc-list"

    rm -rf "$_sig_dir"
}
