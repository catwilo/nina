# noemap — NOEMAP_SSH_ROLE override bug — Investigation & Fix Tracking

Session: 2026-09-03 (tx1, Termux)
Status: INVESTIGATION IN PROGRESS
Priority: P1
Task: noemap::03

## Previously resolved (noemap::01, done)

install.sh never cloned ~/.noemap-registry, causing node_alias()/
registry_row_by_hostkey() (identity.sh) to silently degrade to empty.
Fixed: install.sh now clones the registry (hard-fail) before the
symlink block, right after DATADIR is created. Verified via sandboxed
install (HOME/PREFIX override) in both states -- registry absent
(clones, exit 0) and registry present (skips, idempotent, exit 0).
Shipped to origin/main (commit 94b2d72). Not yet deployed to tx2.

## Problem Statement

This note describes the former SSH launcher. Use `nya` for current
remote operations.

Running install.sh calls ssh_key_bootstrap, which uses the former SSH
launcher and produces an interactive password prompt against tx2, even though
ssh_key_bootstrap explicitly sets NOEMAP_SSH_ROLE=automation to force
BatchMode (fail-fast, never prompt) via ssh_config's Match block.

## Root Cause

At line 72, the former SSH launcher runs:

    export NOEMAP_SSH_ROLE=interactive

This is unconditional. When ssh_key_bootstrap (install.sh line 337)
exports NOEMAP_SSH_ROLE=automation and invokes the launcher to run `true`
without terminal input or output (lines 395 and 432), the launcher
inherits the value. Line 72 immediately overwrites it with "interactive"
before connecting.

Consequence: by the time _ssh_connect() (launcher lines 81-88) actually
invokes ssh, NOEMAP_SSH_ROLE is "interactive", not "automation". This
activates ssh_config's Match block for ControlMaster (line 26-27,
config/ssh_config) instead of the BatchMode block (line 38-39). Without
BatchMode yes, ssh falls back to its default behavior: prompt for a
password when no authorized key exists yet on the target.

Confirmed NOT the cause (ruled out):
- ssh_config's automation Match block (line 38-39) is correctly defined
  and would work if NOEMAP_SSH_ROLE reached ssh as "automation".
- ssh_key_bootstrap (both the install.sh-embedded copy, lines 334-440,
  and the extracted lib/ssh_bootstrap.sh) correctly exports
  NOEMAP_SSH_ROLE=automation and redirects the launcher's stdin from
  `/dev/null`.
- The bug is isolated to line 72 of the former launcher.

## Fix Plan (NOT YET IMPLEMENTED)

1. At line 72 of the former launcher, export NOEMAP_SSH_ROLE=interactive
   only if the caller has left the variable unset. For example:
     : "${NOEMAP_SSH_ROLE:=interactive}"
     export NOEMAP_SSH_ROLE
   This preserves current behavior for direct human invocation (no
   prior value set -> defaults to interactive) while letting
   ssh_key_bootstrap's automation value survive a call to the launcher.
2. Verify no other caller relies on the unconditional overwrite
   (grep for NOEMAP_SSH_ROLE across the repo before changing).
3. Smoke test: reproduce the failing case (a devices.db entry for a
   host with no authorized key yet) and confirm the launcher fails fast
   with NOEMAP_SSH_ROLE=automation. Verify that invoking it directly from
   an interactive shell still uses ControlMaster and prompts if needed.
4. Root-cause confirmation still needs one more live check: run `noemap`
   itself (not just install.sh) end-to-end against the now-cloned local
   registry, and confirm noemap's own local config/state matches what
   the registry (source of truth) says -- if any expected local file is
   missing, create it, then re-confirm noemap actually reads/uses it.

## Files Read So Far (this bug)
- Former SSH launcher (full)
- install.sh lines 304-461 (ssh_key_bootstrap embedded copy + config/ssh_config)
- lib/ssh_bootstrap.sh (full, ruled out)
- config/ssh_config (full)

## NEXT STEP
The remaining steps at the time of this investigation were to apply
and test the launcher fix, then verify noemap against the registry.
