#!/bin/sh
# Discover Ed25519 for new entries and match an existing pin across key types.

_get_host_key_fingerprint() {
    _hk_ip="$1"
    _hk_port="${2:-22}"
    _hk_expected="${3:-}"
    has_cmd ssh-keyscan || return 0
    has_cmd ssh-keygen || return 0

    _hk_types=ed25519
    if [ -n "$_hk_expected" ]; then
        _hk_types=ed25519,ecdsa,rsa
    fi

    ssh-keyscan -t "$_hk_types" -p "$_hk_port" -T 3 "$_hk_ip" 2>/dev/null |
        ssh-keygen -E sha256 -lf - 2>/dev/null |
        awk -v expected="$_hk_expected" '
            $2 == expected && NF { print $2; matched=1; exit }
            $2 ~ /^SHA256:/ && !first { first=$2 }
            END { if (!matched && first) print first }
        '
}
