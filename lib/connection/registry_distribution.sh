#!/bin/sh
# Reconcile peers using a fixed snapshot and validate every worker result.

_distribute_registry() {
    _dr_dir="$(dirname "$NODES_DB")"
    _registry_sync_local "$_dr_dir" || return 1
    _dr_revision="$(git -C "$_dr_dir" rev-parse HEAD)" || return 1
    _dr_targets="$(NINA_STATUS_TRANSPORT=1 _devices_list 1)" || return 1
    if [ -z "$_dr_targets" ]; then
        log INFO "no active peers for registry distribution"
        return 0
    fi
    has_cmd nya && has_cmd python3 || {
        log WARN "registry distribution requires nya and python3"
        return 1
    }
    _dr_rc=0
    _dr_json="$(NINA_NYA_TARGETS="$_dr_targets" NYA_SOURCE_CMD='printenv NINA_NYA_TARGETS' \
        NYA_BUILTIN_GROUPS=1 nya -m json @all \
        "cd \"\$HOME/.nina-registry\" &&
        [ \"\$(git branch --show-current)\" = main ] &&
        [ -z \"\$(git status --porcelain)\" ] &&
        GIT_TERMINAL_PROMPT=0 git fetch origin main &&
        [ \"\$(git rev-parse FETCH_HEAD)\" = '$_dr_revision' ] &&
        git merge --ff-only --no-overwrite-ignore FETCH_HEAD &&
        [ \"\$(git rev-parse HEAD)\" = '$_dr_revision' ] &&
        [ -z \"\$(git status --porcelain)\" ]" </dev/null)" || _dr_rc=$?

    if _dr_pending="$(printf '%s' "$_dr_json" | python3 -c '
import json
import sys

expected = {line.split()[0] for line in sys.argv[1].splitlines() if line.split()}
try:
    results = json.load(sys.stdin)["workers"]
    workers = {item["alias"]: item["exit"] for item in results}
    if len(workers) != len(results) or workers.keys() - expected:
        raise ValueError("unexpected workers")
    if any(type(code) is not int for code in workers.values()):
        raise ValueError("invalid worker exit code")
except (ValueError, TypeError, KeyError, AttributeError):
    sys.exit(1)
print(" ".join(sorted(alias for alias in expected if workers.get(alias) != 0)))
' "$_dr_targets")"; then
        if [ -n "$_dr_pending" ]; then
            log WARN "registry pending on: $_dr_pending"
        elif [ "$_dr_rc" -eq 0 ]; then
            _dr_origin="$(git -C "$_dr_dir" ls-remote --exit-code origin refs/heads/main)" || return 1
            [ "$(printf '%s\n' "$_dr_origin" | cut -f1)" = "$_dr_revision" ] &&
                [ "$(git -C "$_dr_dir" rev-parse HEAD)" = "$_dr_revision" ] &&
                [ -z "$(git -C "$_dr_dir" status --porcelain)" ] || {
                log WARN "registry changed during distribution; retry nina distribute"
                return 1
            }
            log OK "registry distributed to every active peer"
            return 0
        else
            log WARN "nya exited with $_dr_rc despite complete worker results"
        fi
    else
        log WARN "invalid or missing distribution results (nya exit $_dr_rc)"
    fi
    return 1
}
