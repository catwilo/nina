#!/usr/bin/env bats
# github_key.bats -- reconciliacion de la clave del nodo con GitHub.
# Cubre los tres casos: ausente, presente, --add. gh se stubbea en
# $BIN/gh; nunca se toca GitHub real.

load helpers

setup() {
    setup_env
    # shellcheck source=/dev/null
    . "$LIB_NINA/connection/github_key.sh"

    mkdir -p "$HOME/.ssh"
    ssh-keygen -q -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519"
    _BODY="$(awk 'NF >= 2 {print $2; exit}' "$HOME/.ssh/id_ed25519.pub")"

    export BIN="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$BIN"
    export GH_LOG="$BATS_TEST_TMPDIR/gh.log"
    : > "$GH_LOG"
}

# _stub_gh <body> -- gh stub: auth ok; ssh-key list emite una fila con
# el formato real (titulo, tipo, base64, fecha, id, uso) solo si el
# body no esta vacio; ssh-key add loguea la invocacion.
_stub_gh() {
    export AUTHORIZED_BODY="$1"
    cat > "$BIN/gh" <<'FAKE_GH'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
    "auth status") exit 0 ;;
    "ssh-key list")
        [[ -n "${AUTHORIZED_BODY:-}" ]] && \
            printf 'nodo\tssh-ed25519\t%s\t2026-01-01T00:00:00Z\t1\tauthentication\n' "$AUTHORIZED_BODY"
        exit 0 ;;
    "ssh-key add")
        printf 'add %s\n' "$*" >> "$GH_LOG"
        exit 0 ;;
esac
exit 0
FAKE_GH
    chmod +x "$BIN/gh"
    export PATH="$BIN:$PATH"
}

# --- _gk_key_body ------------------------------------------------------

@test "gk_key_body: extrae el cuerpo base64 de la clave publica" {
    run _gk_key_body "$HOME/.ssh/id_ed25519.pub"
    [ "$status" -eq 0 ]
    [ "$output" = "$_BODY" ]
}

@test "gk_key_body: archivo inexistente -> exit 1" {
    run _gk_key_body "$BATS_TEST_TMPDIR/nope.pub"
    [ "$status" -ne 0 ]
}

# --- _do_github_key --check -------------------------------------------

@test "github-key --check: clave autorizada -> exit 0" {
    _stub_gh "$_BODY"
    run _do_github_key --check
    [ "$status" -eq 0 ]
    [[ "$output" == *"already authorized"* ]]
}

@test "github-key --check: clave ausente -> exit 1" {
    _stub_gh ""
    run _do_github_key --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"NOT authorized"* ]]
}

@test "github-key --check es el default sin flag" {
    _stub_gh ""
    run _do_github_key
    [ "$status" -eq 1 ]
    [[ "$output" == *"NOT authorized"* ]]
}

@test "github-key --check: gh no autenticado -> exit 1" {
    cat > "$BIN/gh" <<'FAKE_GH'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
    "auth status") exit 1 ;;
esac
exit 0
FAKE_GH
    chmod +x "$BIN/gh"
    export PATH="$BIN:$PATH"
    run _do_github_key --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"not authenticated"* ]]
}

# --- _do_github_key --add ---------------------------------------------

@test "github-key --add: clave ausente -> invoca gh ssh-key add y re-verifica" {
    cat > "$BIN/gh" <<'FAKE_GH'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
    "auth status") exit 0 ;;
    "ssh-key list")
        [[ -f "$GH_ADDED" ]] && \
            printf 'nodo\tssh-ed25519\t%s\t2026-01-01T00:00:00Z\t1\tauthentication\n' "$(cat "$GH_ADDED")"
        exit 0 ;;
    "ssh-key add")
        printf '%s\n' "$KEY_BODY" > "$GH_ADDED"
        exit 0 ;;
esac
exit 0
FAKE_GH
    chmod +x "$BIN/gh"
    export PATH="$BIN:$PATH"
    export KEY_BODY="$_BODY"
    export GH_ADDED="$BATS_TEST_TMPDIR/added"

    run _do_github_key --add
    [ "$status" -eq 0 ]
    [[ "$output" == *"authorized"* ]]
    [ -f "$GH_ADDED" ]
}

@test "github-key --add: clave ya autorizada -> no invoca gh ssh-key add" {
    _stub_gh "$_BODY"
    run _do_github_key --add
    [ "$status" -eq 0 ]
    [[ "$output" == *"already authorized"* ]]
    [ ! -s "$GH_LOG" ]
}

@test "github-key: flag desconocido -> exit 1" {
    _stub_gh ""
    run _do_github_key --bogus
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown option"* ]]
}
