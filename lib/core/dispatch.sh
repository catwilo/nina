#!/bin/sh
# dispatch.sh -- top-level subcommand router (nina).

_dispatch_lock_wrap() {
    init_session
    trap 'release_lock; cleanup_session' EXIT
    trap 'release_lock; cleanup_session; trap - INT;  kill -INT  "$$"' INT
    trap 'release_lock; cleanup_session; trap - TERM; kill -TERM "$$"' TERM
    ensure_dirs
    acquire_lock
}

_dispatch_usage() {
    cat <<USAGE
usage: nina <subcommand> [options]

subcommands:
  Use nina --help for the command list.

options:
  -h, --help      show this help
USAGE
}

nina_dispatch() {
    _sub="${1:-all}"
    case "$_sub" in
        self-register|ssh-setup|bootstrap-keys|distribute|status|devices|github-key|identity|all)
            if [ "$#" -gt 0 ]; then
                shift
            fi
            ;;
        -h|--help) _print_help; exit 0 ;;
        *) _dispatch_usage >&2; exit 1 ;;
    esac

    # status is read-only and is invoked recursively: nya calls
    # `nina status --remote-only` to resolve targets, and nya is called
    # from nina's own distribution paths. Taking the lock here would make
    # the child status fail with "already running" and break every
    # registry/distribution step. Mutating subcommands keep the lock.
    case "$_sub" in
        status) ;;
        devices)
            case "${1:-list}" in list|all|--help|-h|hostkey-refresh) ;; *) _dispatch_lock_wrap ;; esac
            ;;
        github-key)
            case " $* " in *" --add "*) _dispatch_lock_wrap ;; esac
            ;;
        *) _dispatch_lock_wrap ;;
    esac
    log INFO "nina $_sub starting (base=$BASE)"

    case "$_sub" in
        self-register)  _do_self_register ;;
        ssh-setup)      _do_ssh_setup "$@" ;;
        bootstrap-keys) _do_bootstrap_keys ;;
        distribute)
            [ "$#" -eq 0 ] || { _dispatch_usage >&2; return 2; }
            _registry_sync_local "$(dirname "$NODES_DB")" || return $?
            _distribute_registry || return $?
            ;;
        github-key)     _do_github_key "$@" ;;
        status)         _do_status "$@" ;;
        identity)
            case "${1:-}" in
                show)
                    [ "$#" -eq 1 ] || { printf "usage: nina identity show\n" >&2; return 2; }
                    _identity_id=$(node_id) || return 1
                    _identity_alias=$(node_alias) || return 1
                    [ -n "$_identity_id" ] && [ -n "$_identity_alias" ] || { printf "[ERROR] Nina identity is not registered\n" >&2; return 1; }
                    printf "%s %s\n" "$_identity_id" "$_identity_alias" ;;
                alias)
                    [ "$#" -eq 2 ] || { printf "usage: nina identity alias <node-id>\n" >&2; return 2; }
                    _identity_block=$(blockdb_get "$NODES_DB" node_id "$2")
                    blockdb_field "$_identity_block" alias ;;
                prefix)
                    [ "$#" -eq 1 ] || { printf 'usage: nina identity prefix\n' >&2; return 2; }
                    nina_node_prefix_ensure ;;
                letter)
                    if [ "${2:-}" = set ]; then
                        if [ "$#" -eq 3 ]; then
                            nina_node_letter_set "$3"
                        elif [ "$#" -eq 4 ]; then
                            nina_node_letter_set "$3" "$4"
                        else
                            printf 'usage: nina identity letter set [alias] A-Z\n' >&2; return 2
                        fi
                    else
                        [ "$#" -eq 1 ] || { printf 'usage: nina identity letter [set [alias] A-Z]\n' >&2; return 2; }
                        nina_node_letter_ensure
                    fi
                    ;;
                *) printf 'usage: nina identity prefix|letter [set [alias] A-Z]\n' >&2; return 2 ;;
            esac
            ;;
        devices)        _do_devices "$@" ;;
        all)            _do_all ;;
    esac

    log OK "nina $_sub completed"
}
