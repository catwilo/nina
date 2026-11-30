#!/bin/sh
# install.sh  nina installer (symlink model)
#
# Symlinks tools, libs, and managed config files directly from the repo
# checkout, so updates to these files (code, ssh_config) are reflected
# immediately without re-running install.sh. The repo must remain present
# at the checked-out path; deleting it will break the installation.
#
#   Termux : symlink bin/* → $PREFIX/bin, lib/* → ~/.local/share/nina/lib
#   Debian : symlink bin/* → ~/.local/bin, lib/* → ~/.local/share/nina/lib
#   config : symlink config/ssh_config → ~/.local/share/nina/config/ssh_config
#   state  : real files (machine-seed, node-config) remain in ~/.local/share/nina/state
#
# Usage:
#   sh install.sh                     -- install/update nina (idempotent)
#   sh install.sh -h | --help         -- show this help
#
# Idempotent: safe to re-run. state/machine-seed stays user-owned, never overwritten.


set -eu

log()  { printf '[%s] %s\n' "$1" "$2"; }
fail() { log ERROR "$1"; exit 1; }
has()  { command -v "$1" >/dev/null 2>&1; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

_usage() {
    cat <<USAGE
usage: install.sh [command]

commands:
  (none)              install/update nina (idempotent, default)
  -h, --help          show this help
USAGE
}

# ---------------------------------------------------------------------------
# install -- full idempotent install/update (default command)
# ---------------------------------------------------------------------------
_do_install() {

# ---------------------------------------------------------------------------
# Resolve install destinations
# ---------------------------------------------------------------------------
case "${PREFIX:-}" in
    */com.termux/*) BINDIR="$PREFIX/bin" ;;
    *) BINDIR="$HOME/.local/bin" ;;
esac
DATADIR="$HOME/.local/share/nina"
LIBDIR="$DATADIR/lib"
STATEDIR="$DATADIR/state"
CFGDIR="$DATADIR/config"

log INFO "tools -> $BINDIR"
log INFO "libs  -> $LIBDIR"

mkdir -p "$BINDIR" "$LIBDIR" "$STATEDIR" "$CFGDIR" "$DATADIR/logs"
chmod 700 "$DATADIR"


# ---------------------------------------------------------------------------
# Registry bootstrap (nina identity/hostkey trust -- load-bearing, hard-fail)
#   Clones the git-backed master registry so this node can read cloud-
#   registered node identities/hostkeys. Without it, node_alias()/
#   registry_row_by_hostkey() silently degrade to empty (identity.sh),
#   causing spurious alias prompts and password fallback instead of
#   hostkey-based trust. Idempotent: skipped if already cloned.
# ---------------------------------------------------------------------------
REGISTRY_DIR="$HOME/.nina-registry"
if [ ! -d "$REGISTRY_DIR/.git" ]; then
    log INFO "cloning nina registry..."
    if git clone git@github.com:catwilo/nina-registry.git "$REGISTRY_DIR"; then
        log OK "registry cloned: $REGISTRY_DIR"
    else
        log WARN "registry clone failed (no SSH key authorized on GitHub for this node?) -- continuing without it"
        log WARN "authorize the key on GitHub, then re-run: sh install.sh"
    fi
else
    log INFO "registry already cloned: $REGISTRY_DIR"
fi
# ---------------------------------------------------------------------------
# Symlink lib/ as a single directory (source of truth stays the repo).
# lib/ is now organized in subfolders (core/identity/discovery/misc); a
# per-file *.sh glob here would silently link nothing.
# ---------------------------------------------------------------------------
rm -rf "$LIBDIR"
ln -sf "$SCRIPT_DIR/lib" "$LIBDIR"
log INFO "libs linked"

# ---------------------------------------------------------------------------
# Symlink readme.txt (help text, read at runtime by _print_help)
# ---------------------------------------------------------------------------
if [ -f "$SCRIPT_DIR/readme.txt" ]; then
    ln -sf "$SCRIPT_DIR/readme.txt" "$DATADIR/readme.txt"
    log INFO "readme.txt linked"
else
    log WARN "readme.txt not found in repo -- nina -h will fail until present"
fi

# ---------------------------------------------------------------------------
# Symlink tools to BINDIR (executable bit already set in the repo)
# ---------------------------------------------------------------------------
# Files whose name starts with "_" (e.g. bin/_bootstrap) are internal helpers
# sourced by the binary via its own directory, NOT commands meant to be on
# PATH. Skipping them avoids colliding with same-named helpers from other
# toolkit repos (debux, gya), which would otherwise overwrite each other in
# BINDIR and cause a binary to source the wrong bootstrap.
for _b in "$SCRIPT_DIR"/bin/*; do
    [ -f "$_b" ] || continue
    _name="$(basename "$_b")"
    case "$_name" in *.bak) continue ;; _*) continue ;; esac
    ln -sf "$_b" "$BINDIR/$_name"
done
log INFO "tools linked"

# ---------------------------------------------------------------------------
# Seed user data (never overwrite existing)
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Symlink managed config (Include ~/.ssh/config in ssh_config already
# covers per-user overrides, so the file itself stays fully repo-managed).
# ---------------------------------------------------------------------------
if [ -f "$SCRIPT_DIR/config/ssh_config" ]; then
    ln -sf "$SCRIPT_DIR/config/ssh_config" "$CFGDIR/ssh_config"
    log INFO "ssh_config linked"
fi

# state files (machine-seed, node-config) stay user-owned; nothing to seed.

# ---------------------------------------------------------------------------
# Dependency check
# ---------------------------------------------------------------------------
log INFO "checking dependencies..."
_missing=""
for _cmd in awk sed grep cut git ssh ssh-keygen; do
    has "$_cmd" || _missing="$_missing $_cmd"
done
[ -z "$_missing" ] || fail "missing dependencies:$_missing"
if ! has tailscale && ! has ip && ! has ifconfig; then
    log INFO "automatic IP discovery unavailable; manual endpoints are supported"
fi

# ---------------------------------------------------------------------------
# Patch shell rc: export NINA_BASE + aliases (PATH already covers BINDIR)
# ---------------------------------------------------------------------------
RC_FILE="$HOME/.profile"
if has zsh; then RC_FILE="$HOME/.zshrc"
elif has bash; then RC_FILE="$HOME/.bashrc"; fi
case "${SHELL:-}" in
    */zsh)  RC_FILE="$HOME/.zshrc"  ;;
    */bash) RC_FILE="$HOME/.bashrc" ;;
esac
log INFO "shell rc: $RC_FILE"

MARKER="# >>> nina"
if [ -L "$RC_FILE" ]; then
    log WARN "shell rc is a symlink; skipping managed edits: $RC_FILE"
elif grep -qF "$MARKER" "$RC_FILE" 2>/dev/null; then
    log INFO "rc already patched  skipping"
else
    [ -f "$RC_FILE" ] || touch "$RC_FILE"
    cat >> "$RC_FILE" << RC_BLOCK

$MARKER
export NINA_BASE="$DATADIR"
alias nm='nina'
alias nd='nina devices'
# <<< nina
RC_BLOCK
    log OK "patched: $RC_FILE"
fi

# ---------------------------------------------------------------------------
# Ensure BINDIR on PATH (only if missing; respects versioned-dotfile symlinks)
# ---------------------------------------------------------------------------
case ":$PATH:" in
    *":$BINDIR:"*) log INFO "PATH already includes $BINDIR" ;;
    *)
        if [ -L "$RC_FILE" ]; then
            log WARN "$RC_FILE is a symlink (versioned dotfile)  add manually: export PATH=\"$BINDIR:\$PATH\""
        else
            printf '\nexport PATH="%s:$PATH"  # nina bindir\n' "$BINDIR" >> "$RC_FILE"
            log OK "added $BINDIR to PATH in $RC_FILE"
        fi
        ;;
esac

# ---------------------------------------------------------------------------
# SSH key bootstrap through Nina's public CLI.
# Local key management is always available; peer distribution needs nya.
# ---------------------------------------------------------------------------
if [ -x "$BINDIR/nina" ]; then
    if NINA_BASE="$DATADIR" "$BINDIR/nina" bootstrap-keys; then
        if has nya; then
            log OK "SSH peer-key bootstrap completed"
        else
            log INFO "local SSH key checked; peer distribution skipped because nya is unavailable"
        fi
    else
        log WARN "SSH key bootstrap failed -- run: nina bootstrap-keys"
    fi
else
    log WARN "nina executable missing -- SSH key bootstrap skipped"
fi


# ---------------------------------------------------------------------------
# Post-install verification: prove an installed tool resolves its libs.
# ---------------------------------------------------------------------------
if NINA_BASE="$DATADIR" "$BINDIR/nina" status -h >/dev/null 2>&1; then
    log OK "post-install check passed (nina runs standalone)"
else
    fail "post-install check FAILED  nina could not run from $BINDIR (libs at $LIBDIR?)"
fi

printf '\n'
log OK "nina installed  tools in $BINDIR, libs in $LIBDIR"
printf '  Keep the repository checkout in place; installed links use it as their source.\n'
printf '  Run: nina   Devices: nina devices\n\n'

}

# ---------------------------------------------------------------------------
# Top-level dispatch
# ---------------------------------------------------------------------------
case "${1:-}" in
    -h|--help)
        _usage
        exit 0
        ;;
    "")
        _do_install
        ;;
    *)
        log ERROR "unknown command: $1"
        _usage
        exit 1
        ;;
esac
