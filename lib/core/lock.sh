#!/bin/sh
# Local writer lock. Failed contenders never release another process's lock.

_LOCK_DIR=""
_LOCK_RECOVERY=""

acquire_lock() {
    _lock_path="$BASE/tmp/nina.lock"
    if mkdir "$_lock_path" 2>/dev/null; then
        _LOCK_DIR="$_lock_path"
    else
        # A missing PID means the owner may still be starting.
        _lock_owner="$(cat "$_lock_path/pid" 2>/dev/null || true)"
        case "$_lock_owner" in
            ''|0|*[!0-9]*) ;;
            *)
                if ! kill -0 "$_lock_owner" 2>/dev/null &&
                   mkdir "$_lock_path.recovery" 2>/dev/null; then
                    _LOCK_RECOVERY="$_lock_path.recovery"
                    if [ "$(cat "$_lock_path/pid" 2>/dev/null || true)" = "$_lock_owner" ] &&
                       ! kill -0 "$_lock_owner" 2>/dev/null; then
                        log WARN "recovering abandoned registry lock (pid=$_lock_owner)"
                        if rm -f "$_lock_path/pid" && rmdir "$_lock_path" &&
                           mkdir "$_lock_path"; then
                            _LOCK_DIR="$_lock_path"
                        fi
                    fi
                    rmdir "$_LOCK_RECOVERY"
                    _LOCK_RECOVERY=""
                fi
                ;;
        esac
    fi
    if [ -z "$_LOCK_DIR" ]; then
        log ERROR "nina is already running (pid=${_lock_owner:-starting})"
        return 1
    fi
    printf '%s\n' "$$" > "$_LOCK_DIR/pid"
}

release_lock() {
    if [ -n "$_LOCK_DIR" ]; then
        rm -f "$_LOCK_DIR/pid"
        rmdir "$_LOCK_DIR" 2>/dev/null || true
    fi
    if [ -n "$_LOCK_RECOVERY" ]; then
        rmdir "$_LOCK_RECOVERY" 2>/dev/null || true
    fi
    _LOCK_DIR=""
    _LOCK_RECOVERY=""
}
