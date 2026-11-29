
NINA - NODE IDENTITY, INVENTORY AND SSH COORDINATION
====================================================

TOP-LEVEL COMMANDS

  nina
      Run the full pipeline.

  nina self-register
      Register or update this node identity in the shared registry.

  nina ssh-setup <alias>
      Install this node's public key on one registered peer and verify access.

  nina bootstrap-keys
      Distribute SSH keys to registered peers through nya.

  nina github-key [--check|--add]
      Reconcile this node's public key with GitHub.
      --check (default): report whether the key is authorized (exit 1 if not).
      --add: authorize the key via gh ssh-key add; idempotent.
      Fixes nodes whose ~/.tasks remote is git@github.com: but whose key
      is not registered, which makes every pull/push fail with
      "Permission denied (publickey)".

  nina status [--remote-only]
      Emit active nodes in the machine-readable format used by nya.
      --remote-only omits this local node.

  nina -h | --help
      Show this help.

DEVICE MANAGEMENT

  nina devices list
      List active peers and the local node.

  nina devices all
      List every registered node, including suspended nodes.

  nina devices add <alias> <ip> <user> [port]
  nina devices edit <alias>
  nina devices rename <old> <new>
  nina devices remove <alias> [alias...]
  nina devices update-ip <alias> <ip>
  nina devices refresh-ips
  nina devices suspend <alias>
  nina devices resume <alias>

  nina devices node-set <alias> [user] [port] [os] [kind] [root]
      Set this node's identity.

  nina devices node-add <node-id> <alias> <user> <port> <os> <kind> <root>
      Add a node identity.

  nina devices registry-set <node-id> <alias> [user] [port] [os] [kind] [root]
      Update a node identity.

SSH HOST-KEY TRUST

  nina devices hostkey-refresh
      Discover host fingerprints and compare them with the registry.
      This command never changes registry trust.

  nina devices hostkey-accept <alias> <SHA256-fingerprint>
      Accept a fingerprint only when it matches a fresh scan.
      Verify the fingerprint independently through a trusted channel
      before running this command. A network scan alone is not proof
      of the peer's identity.

REMOTE EXECUTION

  Remote commands and file transfers are handled by nya:

      nya <alias> [command...]
      nya <source> <alias>:<destination>
      nya <alias>:<source> <destination>

ARCHITECTURE

  bin/nina                 Public command entry point.
  bin/_bootstrap           Shared data resolution and module loader.
  lib/core/                Dispatch, locking, block database and networking.
  lib/identity/            Node identity and registry transactions.
  lib/connection/          Local keys, host-key discovery, peer SSH and fleet bootstrap.
  lib/commands/            User-facing command routing.

  registry.sh is the only module that writes registry records.
  All registry mutations use one transaction and publication path.
  Host-key discovery and host-key acceptance are separate operations.

DATA AND LOGS

  Registry: ~/.nina-registry/nodes.db
  State:    $NINA_BASE/state
  Logs:     $NINA_BASE/logs

  Installed commands and libraries are symlinked from the repository.
  Keep the repository checkout at its current path.
