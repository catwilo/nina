# Nina

Nina manages node identity, the shared node inventory, SSH host-key trust and
SSH key distribution. Remote execution and file transfer are handled by
[nya](https://github.com/catwilo/nya).

Nina assigns a stable task-ID prefix as part of node registration and exposes
it to Miko through `nina identity prefix`. Miko uses the stable short
letter from `nina identity letter` for new task IDs: letter `C` produces IDs
such as `C17`. The older `N` prefix identifies legacy task IDs such as
`N0123456789abcdef17` when running `miko renumber local`; it is not needed
for normal task creation. Nina assigns letters automatically across registered
nodes. `nina identity letter set [alias] A-Z` is only for a manual correction
when the requested letter is free. These integration commands remain available
but are omitted from the everyday help.

Use `nina status --with-id` for one snapshot containing the local ID, alias,
and active peers.
Use `nina identity alias <id>` to resolve a registered node ID.


Production shell: POSIX sh. Core operations use Git and OpenSSH.
Tailscale tools are optional for address refresh.

## Install

    sh install.sh

The installer creates links from the repository checkout into the user
installation directories. Keep the repository at its current path.

## Top-level commands

| Command | Responsibility |
|---|---|
| `nina` | Run the full pipeline |
| `nina self-register` | Register or update this node identity |
| `nina ssh-setup [alias]` | Without an alias, coordinate keys with all active peers; with an alias, configure only that peer; fleet failures return nonzero |
| `nina github-key [--check\|--add]` | Check or authorize this node key on GitHub |
| `nina distribute` | Retry synchronization on active peers |
| `nina status [--remote-only\|--with-id]` | Emit active nodes; optionally include the local ID |

## Device inventory

`nina devices --help` lists inventory, connection and identity actions.
Identity actions use familiar names: `set-local` configures this node; `create`
registers a new ID and rejects duplicate IDs or occupied aliases; `upsert` creates or updates the given
ID.

Every registry mutation is routed through `lib/identity/registry.sh`. The
registry module owns candidate changes and publication. `nina` without
arguments runs registration and SSH key coordination; `nina all` and
`nina devices list` are removed aliases. Use `nina status` for the active
inventory. The distribution module verifies that every active peer converges on one published revision
and reports nodes that still need an update.

## SSH host-key trust

`nina devices hostkey-refresh` discovers host fingerprints and compares them
with the stored values. A stored fingerprint can match an Ed25519, ECDSA
or RSA key. New discoveries prefer Ed25519. Discovery leaves trust intact.

To accept a fingerprint, first verify it independently through a trusted
channel, then run:

    nina devices hostkey-accept <alias> <SHA256-fingerprint>

The supplied fingerprint must match a fresh scan before the registry is
updated. A scan over the network by itself is not independent verification.

## Module boundaries

- `bin/nina`: public CLI entry point and ordered module loading.
- `bin/_bootstrap`: shared data resolution and module-loading helper.
- `lib/core`: dispatch, lock, block database and network helpers.
- `lib/identity`: node identity and the single registry writer.
- `lib/connection`: local key lifecycle, host-key discovery, peer SSH and
  fleet key bootstrap.
- `lib/commands`: user-facing command routing.

## Remote execution

Nina delegates remote execution and file transfer to `nya`:

    nya <alias> [command...]
    nya <source> <alias>:<destination>
    nya <alias>:<source> <destination>

## Data

The canonical inventory is `~/.nina-registry/nodes.db`. Local state and logs
are under `$NINA_BASE/state` and `$NINA_BASE/logs`.
