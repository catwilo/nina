# Nina architecture

Nina keeps node identity and SSH metadata in ~/.nina-registry/nodes.db.
Endpoints can be registered manually or refreshed from Tailscale. Nya
consumes the active peer inventory for remote operations.

## Responsibilities

- bin/nina loads modules and routes the public CLI.
- lib/core manages writer locks, sessions and the block database format.
- lib/identity/identity.sh manages the local identity and offline cache.
- Node registration assigns the stable task-ID prefix, exposed to consumers
  through `nina identity prefix`.
- lib/identity/inventory.sh emits a consistent snapshot. The public format
  keeps six fields. The transport snapshot adds role and host fingerprint.
- `nina status --with-id` appends `node_id=<ID>` to the local row so a
  consumer can read identity and transport targets in one snapshot.
- `nina identity alias <id>` resolves registered owners for lock reports.
- lib/identity/registry.sh owns mutations and publication. A private Git
  index keeps rejected changes out of the local worktree. A competing
  publish triggers bounded retries against the new origin state.
- lib/connection/registry_distribution.sh compares Nya's worker results
  to the same active inventory used to launch the run. Every peer must
  settle through sync-core on the same published revision, and origin is checked again. Unreachable and
  missing peers remain pending for nina distribute.
- lib/connection owns SSH keys, host fingerprint discovery and peer setup.
- lib/commands maps CLI operations to the owning modules. Device identity
  actions use set-local for this node, create for create-only registration,
  and upsert for create-or-update by node ID. Duplicate checks run on the
  transaction candidate; omitted upsert fields preserve existing metadata.
  Registration replaces an alias-only placeholder in the same transaction.
  Local identity setup fails if the seed cannot be read or persisted, and
  self-registration must succeed before the full SSH setup proceeds.

Publication and peer synchronization have separate outcomes. A successful
push survives a failed peer update. Read-only commands bypass the writer
lock and a rejected contender cannot release the holder's lock.

Suspended peers are excluded from the transport snapshot. The public
status command prints the local node first and never changes its state.

## Short node letters

Every registry transaction fills missing letters A-Z in registry order,
including suspended nodes, and rejects duplicate or invalid letters.
Existing letters remain stable on updates. Manual reassignment, including by node alias, checks uniqueness in the
registry transaction. Consumers read it through `nina identity letter`.

Tailscale discovery prefers its CLI, then VPN interfaces with one unique
CGNAT address. Registry identity fields are validated before mutation.
An occupied alias requires matching local host identity or explicit consent.
New node IDs require SHA-256; registered historical checksum IDs remain
valid so existing task prefixes and registry identities survive upgrades.
SSH exchanges keys in parallel and serializes authorized_keys updates
through a portable lock shared by local and remote exchange paths.
