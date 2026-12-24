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

ssh_key_bootstrap() (
    nina_ensure_local_key || exit $?
    [ -s "$NODES_DB" ] || { log INFO "no peers registered"; exit 0; }
    has_cmd nya || { log WARN "nya unavailable"; exit 1; }

    _sb_dir="$(mktemp -d "${TMPDIR:-/tmp}/nina-bootstrap.XXXXXX")" || exit 1
    trap 'rm -rf "$_sb_dir"' EXIT
    _sb_local="$(node_alias)" || exit 1
    _sb_command="$(_ssh_authorize_command)" || exit 1
    blockdb_aliases "$NODES_DB" > "$_sb_dir/aliases" || exit 1
    _sb_pids=""
    _sb_failed=0

    # Exchange keys concurrently, then install incoming keys serially.
    while IFS= read -r _sb_alias; do
        [ -n "$_sb_alias" ] && [ "$_sb_alias" != "$_sb_local" ] || continue
        _sb_row="$(blockdb_get "$NODES_DB" alias "$_sb_alias")"
        _sb_state="$(blockdb_field "$_sb_row" state)"
        [ "${_sb_state:-active}" = active ] || continue
        _sb_ip="$(blockdb_field "$_sb_row" ip)"
        _sb_port="$(blockdb_field "$_sb_row" port)"
        _sb_port="${_sb_port:-8022}"
        (
            if [ -z "$_sb_ip" ] || ! reachable_ssh "$_sb_ip" "$_sb_port"; then
                log WARN "peer $_sb_alias unreachable ($_sb_ip:$_sb_port)"
                exit 1
            fi
            if ! nya --stdin "$_sb_alias" "$_sb_command" < "$NINA_SSH_PUBLIC_KEY"; then
                log WARN "key setup failed on $_sb_alias; run nina ssh-setup $_sb_alias"
                exit 1
            fi
            _sb_remote="$(nya "$_sb_alias" 'cat ~/.ssh/id_ed25519.pub' </dev/null)" || exit 1
            if ! printf '%s\n' "$_sb_remote" | _sb_clean_pubkey > "$_sb_dir/$_sb_alias.pub"; then
                log WARN "remote public key unavailable from $_sb_alias"
                exit 1
            fi
        ) &
        _sb_pids="$_sb_pids $!"
    done < "$_sb_dir/aliases"

    for _sb_pid in $_sb_pids; do
        wait "$_sb_pid" || _sb_failed=1
    done
    for _sb_pub in "$_sb_dir"/*.pub; do
        [ -s "$_sb_pub" ] || continue
        if sh -c "$_sb_command" < "$_sb_pub"; then
            log OK "keys exchanged with $(basename "$_sb_pub" .pub)"
        else
            log WARN "local key installation failed: $(basename "$_sb_pub" .pub)"
            _sb_failed=1
        fi
    done
    exit "$_sb_failed"
)
