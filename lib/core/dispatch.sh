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
  self-register   register this node identity in nodes.db
  ssh-setup       install and verify SSH key for one registered peer
  bootstrap-keys  distribute SSH keys to registered peers
  github-key      check or authorize this node's key on GitHub
                  (--check default, --add to authorize)
  status          emit "alias ip user port kind os" per line; first is local
  devices         manage registered devices
  all             run the full pipeline (default)

options:
  -h, --help      show this help
USAGE
}

nina_dispatch() {
    _sub="${1:-all}"
    case "$_sub" in
        self-register|ssh-setup|bootstrap-keys|status|devices|github-key|all)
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
        github-key)     _do_github_key "$@" ;;
        status)         _do_status "$@" ;;
        devices)        _do_devices "$@" ;;
        all)            _do_all ;;
    esac

    log OK "nina $_sub completed"
}
