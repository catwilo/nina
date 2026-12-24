#!/bin/sh
# discovery.sh -- tailscale-only orchestration for nina subcommands.

_do_self_register() {
    _self_register
}

_do_all() {
    _self_register || return $?
    ssh_key_bootstrap
}
