# Schema

Written on 2026-12-15 from the migrations up to: coordinator `0019` (registry `0002`), hub `0024`, mirror schema 13; brought up to hub `0025` on 2026-12-16; hub `0027` and `0028` and mirror schema 15 added on 2026-12-30 (`0026`, pairing receipts and device revisions, is not described here); hub `0029` added on 2026-12-31. Everything here is read from the migrations and the code that applies them; where they do not say, this file says so. When a migration lands after these, the migration is right and this file is stale.

There are three stores:

| Store | Engine | Opened by | Migrations |
| --- | --- | --- | --- |
| The coordinator's store (one database per account, plus `registry`) | PostgreSQL 17, a private cluster per Mac (D-041) | `WorkspaceStorage`, used only by the coordinator | `Sources/WorkspaceStorage/SQL/NNNN_*.sql`, `SQL/registry/NNNN_*.sql` |
| The hub | PostgreSQL, hosted or Compose | `Hub/crates/b4hub-db` | `Hub/crates/b4hub-db/migrations/NNNN_*.sql` (sqlx) |
| The phone's mirror | SQLite (`mirror.sqlite`) | `WorkspaceMirror`, used only by the iOS app and, read-only, its widget | Swift statement lists in `Sources/WorkspaceMirror/MirrorSchema.swift` |

Conventions shared by the Mac's store and the mirror: column names are the protocol structs' property names, quoted camelCase; timestamps are ISO 8601 text (`Timestamp.now()`), not `timestamptz`; JSON is `jsonb` on Postgres and JSON text on SQLite; ids are text. The hub keeps the Mac's quoted camelCase columns on the tables it mirrors and uses snake_case for its own tables and columns.

A clock (`hlc`) is `<12 hex digits of epoch ms>-<4 hex digits of counter>-<device id>`, compared as a plain string; every SQL comparison of one uses `COLLATE "C"` (coordinator `0004`, hub `0003`).

## 1. The coordinator's store

**What it is for.** Everything the Mac knows: connections to runtimes, threads, turns, transcript items, runtime requests, drafts, environments, view settings, plus the change log that feeds the hub. The coordinator starts a private PostgreSQL cluster on a Unix socket (D-041) and is the only process that opens it, through `WorkspaceStorage` (`WorkspaceDatabase`, `AccountRegistry`). The cluster holds a `registry` database (the accounts that signed in on this Mac) and one `workspace_<id>` database per account (`AccountRegistry.databaseName(id:)`; `<id>` is 16 lowercase hex characters). `PlatformPaths`' default database name, before accounts, is `workspace`.

### How migrations are applied

- `Migrator` (`Sources/WorkspaceStorage/Migrator.swift`) applies `SQL/NNNN_name.sql` in name order, each file in its own transaction, and records it in `public."schemaMigrations"` (`name` text primary key, `appliedAt` text). A session advisory lock (`Migrator.migrationLockKey`) covers the whole chain; `WorkspaceDatabase.migrateWithBackup` also takes the remote-apply lock so no local or remote write runs during a migration.
- Before any pending migration runs on a database that already has tables, the store writes a JSON-lines snapshot of it (`MigrationBackup.swift`) in `backups/<database>/` under the data directory (`StoreBoot`); if the snapshot cannot be saved, nothing is migrated. (The pinned PostgreSQL build has no `pg_dump`; D-041.)
- A database whose ledger names a migration newer than the build knows is refused (`incompatible_version`), as is a ledger that is not a prefix of the bundled list.
- `0011_environments` is applied by `EnvironmentHistoryMigrationGuard`, which refuses to run it unless its SHA-256 equals the pinned one. `EnvironmentHistoryGuardTests` pins `0011` to `0015`. After `0017` is applied (and on every open after), `validateProtocolGenerationSchema` checks the shape of `protocolSubscriptions` and `protocolRunSegments`.
- The `registry` database has its own list (`SQL/registry/`), applied by `AccountRegistry` in name order, one transaction each, recorded in `"registryMigrations"`. No backup and no hash check.
- Rule (D-178): a migration that has reached `main` is never edited, not even a comment; a change goes in a new migration. The hub enforces it with `migrations_frozen.rs`; the coordinator pins only `0011` to `0015` in tests.
- The SQLite file of before 0.2 (`workspace.sqlite`) is imported once at first start (`SQLiteImporter.swift`) and retired as `.imported`.

### The change log and its trigger

`b4app_record_change()` (created in `0002`, replaced in `0004`, `0008`, `0009`, `0011`, `0013`, `0015`) runs `AFTER INSERT OR UPDATE OR DELETE` on every synced table. It writes to `changes`: an insert as the whole row, an update as one row per changed column, a delete as a tombstone. It stamps each change with the session setting `b4app.hlc` (set once per transaction by the coordinator; when missing, a clock is derived from the wall time with counter 0) and `b4app.device_id` (default `local`), and for clocked columns upserts `columnClocks` when the new clock is greater. A session with `b4app.replaying = 'on'` (applying remote changes, restoring) records nothing. The clocked column lists in the function must equal `SyncColumns.clocked` in `WorkspaceProtocol`; a test reads them back. For `viewSettings` an insert records and clocks only the key and the non-null columns (`0013`).

Synced tables, in dependency order (`WorkspaceDatabase.syncedTables`), each with a `<table>Changes` trigger: `connections`, `environments`, `environmentFolders`, `threads`, `turns`, `displayItems`, `backgroundTasks`, `runtimeRequests`, `drafts`, `connectionUsage`, `viewSettings`.

### Tables (per-account database)

Types are PostgreSQL. "Synced" means the table has a change-log trigger.

#### `connections` (synced)

A configured runtime: Codex, Claude Code, B4, or an Agent Protocol peer. Created by `0001`; changed by `0005`, `0009`, `0011`, `0014`, `0017`.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | text | PK | |
| `kind` | text | no | CHECK `codex`, `claude`, `b4`, `agentProtocol` (`agentProtocol` added by `0017`) |
| `label` | text | no | |
| `enabled` | boolean | no | default true |
| `profileRevision` | integer | no | default 0 |
| `target` | text | no | executable path or URL; machine-local, blanked on upload |
| `routeKey`, `b4Mode` | text | yes | |
| `localServerId` | text | yes | FK `localServers` ON DELETE SET NULL; blanked on upload |
| `authReference` | text | yes | a `SecretRef`; blanked on upload |
| `nativeScope` | text | yes | |
| `capabilities` | jsonb | no | |
| `status`, `authStatus` | text | no | vocabulary not constrained in SQL |
| `createdAt`, `updatedAt` | text | no | |
| `environmentId` | text | yes | FK `environments` ON DELETE SET NULL; the environment a managed B4 server serves (`0005` as `projectId`, renamed `0011`); index `connectionsByEnvironment` |
| `models` | jsonb | yes | the runtime's model list (`0009`) |
| `commands` | jsonb | yes | the runtime's slash commands (`0014`); written only by the owning Mac, not clocked |
| `peerProfile`, `agentId` | text | yes | Agent Protocol identity (`0017`) |
| `authMode`, `authHeaderName` | text | yes | Agent Protocol auth (`0017`); never uploaded (`SyncFilter.privateProtocolColumns`) |
| `protocolRetiredAt`, `protocolRetiredReason` | text | yes | (`0017`) |

`0017` constraints: `connections_protocol_profile_check` (an `agentProtocol` row needs `peerProfile` in `b4`/`agentProtocol`, a non-empty `agentId` and `nativeScope`, and either no auth fields or a consistent `authMode` in `none`/`bearer`/`header`); `connections_protocol_retirement_check` (both retirement fields null, or both set with reason `agent_protocol_cutover`).

#### `threads` (synced)

A conversation on one connection. Created by `0001`; changed by `0004`, `0008`, `0009`, `0011`, `0017`, `0018`.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | text | PK | |
| `connectionId` | text | no | FK `connections` ON DELETE RESTRICT |
| `nativeThreadId` | text | no | the runtime's id |
| `nativeScope` | text | no | default `''` |
| `title` | text | no | default `''`; clocked |
| `context` | text | yes | |
| `pinned`, `archived` | boolean | no | default false; clocked |
| `continuity` | text | no | CHECK `available`, `missing`, `identity_changed` |
| `createdAt`, `updatedAt` | text | no | |
| `environmentId` | text | yes | FK `environments` ON DELETE SET NULL (`0004` as `projectId`, renamed `0011`); clocked; index `threadsByEnvironment` |
| `readTurnId` | text | yes | the read marker, the turn read through (`0004`, backfilled to the latest terminal turn); clocked |
| `userDeletedAt` | text | yes | set when the owner deletes the thread; never cleared (`0008`); clocked |
| `model`, `permission` | text | yes | the composer's choice (`0009`); clocked |
| `tasksSeenAt` | text | yes | when the owner last looked at the thread's background tasks (`0018`); clocked and phone-writable |

UNIQUE (`connectionId`, `nativeScope`, `nativeThreadId`); index `threadsByConnection` (`connectionId`, `updatedAt`); `threads_protocol_owner_key` UNIQUE (`id`, `connectionId`) (`0017`, for the protocol tables' foreign keys).

#### `turns` (synced)

One send and the runtime's answer, or a turn the runtime started itself. Created by `0001`; changed by `0016`, `0017`.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | text | PK | |
| `threadId` | text | no | FK `threads` ON DELETE CASCADE |
| `operationId` | text | no | UNIQUE |
| `nativeTurnId`, `inputRef`, `outcome` | text | yes | |
| `status`, `submission` | text | no | not constrained in SQL (`0004`'s backfill reads `status = 'terminal'`) |
| `createdAt`, `updatedAt` | text | no | |
| `openWork` | integer | no | default 0; agents the turn started that are still running (`0016`); not clocked |
| `origin` | text | yes | null for a turn the owner sent, else the runtime's word (`0016`) |

Index `turnsByThread` (`threadId`, `createdAt`); `turns_protocol_owner_key` UNIQUE (`id`, `threadId`) (`0017`).

#### `displayItems` (synced)

One transcript item. Created by `0001`. Columns: `id` text PK; `threadId` text not null, FK `threads` CASCADE; `turnId` text null, FK `turns` SET NULL; `nativeItemId` text null; `role`, `type` text not null; `payload` jsonb not null (over 1 MiB travels truncated, `SyncFilter`); `sequence` integer not null; `provenance` text not null, CHECK `live`, `snapshot`, `cache`; `createdAt` text not null. UNIQUE (`threadId`, `sequence`).

#### `backgroundTasks` (synced)

A long-running thing a turn left behind: a dev server, a watched command, a sub-agent's shell. Created by `0018`. Only the owning Mac writes it, so no column is clocked (a change logs whole on insert and per column on update, and a remote change to it is skipped); it goes to the hub whole (`SyncFilter` does not truncate it).

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | text | PK | |
| `threadId` | text | no | FK `threads` ON DELETE CASCADE; index `backgroundTasksByThread` |
| `turnId`, `displayItemId` | text | yes | no foreign key: a history reload rewrites a thread's items and the task outlives them |
| `parentTaskId` | text | yes | the task that started this one |
| `runtime`, `kind`, `nativeId` | text | no | UNIQUE (`threadId`, `nativeId`) |
| `stopHandle` | text | yes | what the adapter needs to stop it |
| `status` | text | no | `running`, `stopping`, `completed`, `failed`, `stopped`, `lost` |
| `endReason` | text | yes | `exited`, `userStop`, `modelStop`, `threadDeleted`, `runtimeStopped`, `runtimeExited`, `coordinatorRestarted`, `vanished`, `evicted`, `unknown` |
| `title` | text | no | default `''` |
| `details` | jsonb | no | default `{}`; `{"v": 1, "command", "cwd", "url", "exitCode", "monitor", "backgroundedBy"}` |
| `stopRequestedAt`, `endedAt` | text | yes | |
| `startedAt`, `updatedAt` | text | no | |

A finished row is kept 24 hours after `endedAt`, then removed.

#### `runtimeRequests` (synced)

An approval or question the runtime asked. Created by `0001`; index added by `0004`. Columns: `id` text PK; `nativeRequestId` text not null; `threadId` text not null, FK `threads` CASCADE; `turnId` text null, FK `turns` SET NULL; `adapterGeneration` integer not null; `kind` text not null; `state` text not null, CHECK `pending`, `resolved`, `expired`; `payload` jsonb not null; `createdAt`, `updatedAt` text not null. UNIQUE (`threadId`, `adapterGeneration`, `nativeRequestId`); index `runtimeRequestsByThread` (`threadId`, `state`).

#### `drafts` (synced)

The composer's unsent text for a thread. Created by `0001`. `threadId` text PK, FK `threads` CASCADE; `text` text not null; `updatedAt` text not null. All three clocked; the change log keys it by `threadId`.

#### `environments` and `environmentFolders` (synced)

An environment is a named set of folders threads work in. Created by `0004` as `projects` and `projectFolders`, renamed by `0011` (which also rewrote the names stored in `changes` and `columnClocks`).

`environments`: `id` text PK; `name` text not null default `''`, clocked; `manual` boolean not null default false (true when a person made it, false when derived from a folder); `createdAt`, `updatedAt` text not null.

`environmentFolders`: `id` text PK; `environmentId` text not null, FK `environments` CASCADE; `path` text not null UNIQUE (a `SessionService.canonicalDirectory` form); `createdAt` text not null. Index `environmentFoldersByEnvironment` (`environmentId`, `createdAt`).

#### `connectionUsage` (synced)

Each connection's latest plan reading and B4 token totals, for the phone, kept in step by the coordinator from `usageReadings` and `tokenUsage`. Created by `0007`. `connectionId` text PK, FK `connections` CASCADE; `reading` jsonb null; `tokens` jsonb null; `updatedAt` text not null.

#### `viewSettings` (synced)

The account's thread-list settings, one row whose id is the literal `view` (D-208). Created by `0013`; `density` added by `0015` (which also converted `quietThreads` `small`/`tiny` to `shown` plus a density, with replaying on so nothing was logged). Columns: `id` text PK; `arrangement`, `quietThreads`, `density` text null; `showArchived` boolean null; `updatedAt` text null. Values are not checked: unknown text is kept and read as the default. Every column is clocked; any device may insert the row; nobody deletes it. No current build reads or sets `density` (since D-298) or `quietThreads` (since D-347); the columns, their clocks and the trigger's list stay.

#### `changes` (local; the outbound log)

Created by `0002`; `hlc` added by `0004`. `seq` bigserial PK (sent to the hub as `deviceSeq`); `deviceId` text not null; `wall` bigint not null (epoch ms); `table`, `rowId` text not null; `op` text not null, CHECK `insert`, `update`, `delete`; `column` text null (updates only); `value` jsonb null (the row for an insert, the new value for an update, null for a delete); `synced` boolean not null default false; `hlc` text not null. Index `changesUnsynced` (`synced`, `seq`). `HubSync` marks rows synced once the hub's `acceptedThrough` covers them; leaving the hub resets every row to unsynced.

#### `columnClocks` (local)

The clock of each clocked column's latest write, for last-writer-wins merging. Created by `0004`. `table`, `rowId`, `column`, `hlc` text not null; PK (`table`, `rowId`, `column`).

#### `devices` (local)

Created by `0002`. `id` text PK; `name` text not null default `''`; `createdAt` text not null. `saveDevice` records this Mac's hub device id and name here. Not synced (`SyncFilter`). Whether anything else reads it beyond backup and restore could not be determined from the code read for this file.

#### `hubLink` (local)

The hub this account's Mac is linked to, at most one row. Created by `0003`; `ownedAs` added by `0010`. `id` integer PK CHECK `id = 1`; `url`, `deviceId`, `deviceName`, `tokenRef` (a `SecretRef`; the token is in the secret store), `orgSlug`, `username`, `joinedAt` text not null; `cursor` bigint not null default 0 (the hub feed position pulled through); `lastPushAt`, `lastError` text null; `ownedAs` text null (the device this Mac last announced its rows as, D-184).

#### Other local-only tables

| Table | Migration | What a row is | Columns |
| --- | --- | --- | --- |
| `localServers` | `0001` | a managed B4 server process | `id` PK; `name` (unique index `localServersByName`); `projectPath` UNIQUE; `nodePath`, `cliPath`; `cliVersion`; `launchMode` CHECK `development`/`source`; `envFilePath`; `requestedPort`, `actualPort`; `generation`; `pid`, `processStartedAt`, `ownershipVerified`; `health`, `statusMessage`; `routes` jsonb; `logPath`; `createdAt`, `updatedAt` |
| `settings` | `0005` | a Mac-only setting ("Keep the Mac awake") | `key` text PK; `value` jsonb not null |
| `usageReadings` | `0006` | the latest plan reading per Codex or Claude connection | `connectionId` PK, FK `connections` CASCADE; `reading` text (JSON `UsageReading`); `observedAt` |
| `tokenUsage` | `0006` | tokens of one finished B4 turn | `turnId` PK (no FK); `connectionId` FK CASCADE; `recordedAt`; `totalTokens` bigint; index (`connectionId`, `recordedAt`) |
| `threadDeletes` | `0008` | progress deleting the runtime's copy of a deleted thread | `threadId` PK, FK `threads` CASCADE; `state` CHECK `waiting`/`done`/`unsupported`; `attempts`; `nextAttemptAt`; `lastError`; `updatedAt` |
| `appFolders` | `0012` | a folder the app made for a thread started with no folder (D-203) | `path` PK; `threadId` UNIQUE (no FK); `createdAt` |

#### LangSmith deployments (local, `0019`)

`deploymentProfiles` pairs a LangSmith workspace (`workspaceID`, UUID primary key) with a credential version (`credentialVersion`, UUID). The credentials live in Keychain.

`deployments` holds the reviewed inputs, the evolving receipt and the recovery flags in one JSONB `record`. PostgreSQL extracts the operation UUID (`id`, primary key) and `version` (bigint) from this record. Each update compares the stored version before advancing it by one. A partial unique index on workspace and lowercased deployment name allows only one row with `reserved` set for that destination. Unconfirmed attempts retain their reservation.

Neither table feeds the change log. Exports and pre-migration backups exclude both tables' rows. These rows alone do not require `--replace`. Both ordinary restore and `--replace` preserve the destination account’s receipts, pending attempts and credential references so the original Mac can still reconcile or remove a hosted server. A new Mac cannot recover these records from an archive. A restore cannot start a deployment or remove a remote resource.

#### Agent Protocol tables (local, `0017`)

`0017` says of itself that it is unpublished and incomplete until the A3 owner-private work is incorporated before release. None of these tables has a change-log trigger. All text columns carry `<> ''` checks; each table has a foreign key (`threadId`, `connectionId`) to `threads (id, connectionId)` ON DELETE RESTRICT. Helper functions: `b4app_protocol_string_array`, `b4app_protocol_namespace_array`, `b4app_protocol_secret_reference` (`secret:` plus a non-empty tail), `b4app_protocol_secret_references`.

| Table | Primary key | What a row is (from the migration's comments and names) |
| --- | --- | --- |
| `protocolSubscriptions` | `threadId` | a thread's subscription to its peer: `nativeThreadId`, exactly one of `generation` or `localObservationEpoch`, `channels` and `namespaces` (JSON arrays), the last applied `appliedEventId`/`appliedSeq`, `coverage` (object), `updatedAt` |
| `protocolRunSegments` | (`connectionId`, `threadId`, `identityEpochKind`, `identityEpochId`, `namespace`, `nativeRunId`) | one run seen under an identity epoch (`b4` or `local`): `rootRunId`, `predecessorRunId`, `localTurnId` (FK `turns (id, threadId)` RESTRICT), `submissionId`, `facts` (object) |
| `protocolOperations` | `operationId` | an operation sent to the peer: `kind`, `operationThreadId`, `targetRunId`, `payload`, `grantReferences` (array of secret references), `expectations`, `fingerprint`, `status`, `acceptedRunId`, `receipt`, timestamps |
| `protocolGrantSecrets` | `reference` | credential material for a grant, referenced by `SecretRef`; the migration says values are written and read only by a dedicated credential component, never RPC, UI or sync. UNIQUE (`reference`, `threadId`, `connectionId`) |
| `protocolGrants` | (`threadId`, `pausedGeneration`, `namespace`, `interruptId`, `proposalHash`) | the owner's decision on a permission interrupt: `grantReference` (FK `protocolGrantSecrets`), `disposition` |
| `protocolPromptAnswers` | same key as `protocolGrants` | the owner's answer to a prompt interrupt: `answer` jsonb (JSON null allowed), `status` |
| `protocolHistoryAnchors` | (`threadId`, `generation`, `anchor`) | a history page position: `coverage`, `revision`, `nextBefore` |

### The `registry` database

`accounts`, one row per hub user who signed in on this Mac. Created by `registry/0001`; two flags added by `registry/0002`.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | text | PK | 16 lowercase hex; the suffix of the database name |
| `hub_url`, `hub_user_id` | text | no | UNIQUE together |
| `device_id` | text | no | this Mac's device on that hub, reused at each sign-in |
| `database` | text | no | UNIQUE; `workspace_<id>` |
| `display_name`, `org_name` | text | no | |
| `token_ref` | text | yes | `SecretRef` of the token; null while signed out |
| `last_signed_in_at` | text | yes | |
| `active` | boolean | no | default false; partial unique index `accounts_one_active` allows one active account |
| `needs_onboarding` | boolean | no | default false (`0002`) |
| `hub_session_left_open` | boolean | no | default false; a log-out that never reached the hub (`0002`) |

## 2. The hub

**What it is for.** The multi-tenant, multi-user server every device of a user syncs through: tenancy and sign-in, the org's change feed, a mirror of each user's synced rows (for snapshots, the relay's routing, and notifications), the relay's coordination between instances, and the push-notification ledger. Only `b4hub-db` opens it. The service connects as `b4hub_app`, which is not the table owner and has neither `SUPERUSER` nor `BYPASSRLS` (`migrate.rs` refuses to continue otherwise); operator commands connect as the owner.

### How migrations are applied

- `b4hub migrate` runs sqlx's embedded migrator (`sqlx::migrate!()`, ledger `_sqlx_migrations`) as the owner, then creates or updates the `b4hub_app` role (SCRAM verifier only) and grants it `SELECT, INSERT, UPDATE, DELETE` on all tables and default privileges for later ones, revoking writes on `_sqlx_migrations` and `hub_settings`, inserts and updates on `entitlement_assignments`, and everything on `operator_actions`. `0018` runs through a guard (`migrate/environment_history.rs`).
- sqlx stores each applied migration's checksum and refuses a database whose applied migration has changed. D-178: never edit a migration once it is on `main`; `Hub/crates/b4hub-db/tests/migrations_frozen.rs` pins the SHA-256 of every file and fails on a change, a removal, or an unpinned new file. All 29 are pinned.
- Numbers have gaps in history only (branches claimed numbers in parallel; several migrations' comments say so); sqlx applies whatever the ledger lacks, in order.
- `0018` to `0024` reached production with `hub-v0.6.0` on 2026-12-14 UTC (`docs/verification/2026-12-13-hub-v0-6-0-on-production.md`); `hub-v0.5.2` ended at `0017`. `0025` reached production with `hub-v0.7.0` on 2026-12-16 UTC (`docs/verification/2026-12-16-hub-v0-7-0-on-production.md`).
- A migration that changes synced rows, including one that only adds a column to a synced table, must end by recomputing `user_usage` for the rows it touched (see "Entitlements and usage" below), and `thread_window` for the threads they belong to (see "The recent window").

### Tenancy and row-level security

Every tenant-private table has `ENABLE` and `FORCE ROW LEVEL SECURITY` and the policy `tenant_isolation`: `org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid`. A transaction that has not set `b4hub.org_id` sees and writes nothing. Migrations that rewrite rows across tenants lift `FORCE` for the statement and put it back (`0003`, `0005`, `0018`; `0020` and `0022` restore whatever flag they found).

Tables without row-level security, and why (from the migrations): `orgs` (a directory, resolved by slug before a tenant is known); `device_tokens`, `enrollment_codes`, `step_up_grants` (looked up by the hash of a presented secret); `user_identities`, `auth_ceremonies`, `auth_handoffs` (looked up before the org is known); `hub_settings` (hub-wide); `operator_actions` (the operators' own; `b4hub_app` has no privilege on it); `hub_instances`, `user_links` (hub-internal routing).

### Tables

Types are PostgreSQL; `now()` defaults are noted as "default now".

#### Tenancy and sign-in

| Table | Migrations | Columns and keys | What a row is |
| --- | --- | --- | --- |
| `orgs` | `0001`, `0005`, `0029` | `id` uuid PK; `slug` text UNIQUE not null; `name` text not null; `created_at` timestamptz default now; `personal` boolean not null default false; `owner_user_id` uuid null FK `users` ON DELETE SET NULL; `suspended_at` timestamptz null, `suspended_reason` text null (`0029`); `window_recomputed_at` timestamptz null, default now (`0029`): when the org's transcripts were last measured, null for an org older than `0029` until `recompute` completes for it | a tenant; a sign-up makes a personal org with one user |
| `users` | `0001`, `0005`, `0029` | `id` uuid PK; `org_id` FK `orgs`; `username`, `display_name` text not null, UNIQUE (`org_id`, `username`); `email` text null (nullable since `0005`); `created_at`; `full_name` text null; `onboarded_at`, `deleted_at` timestamptz null; `suspended_at` timestamptz null, `suspended_reason` text null (`0029`). RLS | a person; suspended while `suspended_at` is set here or on their org |
| `devices` | `0001` | `id` uuid PK; `org_id`, `user_id` FKs; `name` text; `platform` CHECK `macos`/`ios`/`cli`; `created_at`; `last_seen_at`, `revoked_at` null. RLS | an enrolled Mac, phone or CLI |
| `device_tokens` | `0001` | `id` uuid PK; `org_id`, `device_id` FKs; `token_hash` bytea UNIQUE; `created_at`; `revoked_at` null | a device's bearer token, stored as a hash |
| `enrollment_codes` | `0001`, `0004` | `code_hash` bytea PK; `org_id`, `user_id` FKs; `expires_at`; `used_at` null; `created_by_device_id` uuid null FK `devices` (the Mac that minted a pairing code; null for `b4hub enroll`) | a single-use enrollment or pairing code |
| `pairing_mints` | `0004` | `org_id`, `user_id` FKs; `minted_at` default now; index (`org_id`, `user_id`, `minted_at`). No key. RLS | one pairing code minted, for the ten-an-hour limit |
| `user_identities` | `0005`, `0016` | `id` uuid PK; `org_id`, `user_id` FKs; `kind` CHECK `apple`/`passkey`; `created_at`, `last_used_at`; Apple: `apple_sub` UNIQUE, `apple_email`, `apple_refresh_token_enc` bytea (encrypted with `B4HUB_SECRET_KEY`); passkey: `credential_id` bytea UNIQUE, `passkey` jsonb, `user_handle` bytea, `name`. CHECKs tie each kind to its columns; index on `user_id`. `0016` cleared the old default passkey name | a sign-in method |
| `auth_ceremonies` | `0005` | `id` uuid PK; `kind` text; `state` jsonb; `created_at`; `expires_at`; `used_at` null | a sign-in in progress, single use, five minutes |
| `auth_handoffs` | `0005`, `0007` | `code_hash` bytea PK; `ceremony_id` FK `auth_ceremonies`; `org_id`, `user_id` null (since `0007`); `verifier_hash` bytea; `expires_at`; `used_at`; `pending` bytea null (sealed Apple result, `0007`). CHECKs: `pending` or `org_id` set; `org_id` and `user_id` null together | the web Apple flow's result waiting for the app |
| `step_up_grants` | `0014`, `0015` | `token_hash` bytea PK; `org_id`, `user_id`, `device_id` FKs; `method` CHECK `passkey`/`apple`/`code` (`code` from `0015`); `created_at`; `expires_at`; `used_at` null; index on `user_id` | a two-minute, single-use proof of a fresh assertion (D-150, D-151) |

#### The feed and the mirrored tables

`changes` (`0002`, `0003`, `0018`) is the org's append-only feed. Columns: `org_id` uuid FK; `hub_seq` bigserial (the pull cursor); `device_id` uuid FK `devices`; `device_seq` bigint (the device's own sequence: the Mac's `changes.seq`, the phone's `outbox.deviceSeq`); `user_id` uuid FK; `wall` bigint; `"table"`, `row_id` text; `op` CHECK `insert`/`update`/`delete`; `"column"` text null; `value` jsonb null; `hlc` text not null (`0003`); `received_at` timestamptz not null default now (retention is measured by it, `0003`); `value_bytes` integer not null default 0 (the size of `value`, for paging, `0003`). PK (`org_id`, `hub_seq`); UNIQUE (`org_id`, `device_id`, `device_seq`), which makes a retried upload a no-op; index `changes_by_user` (`org_id`, `user_id`, `hub_seq`). RLS.

`column_clocks` (`0003`): `org_id`, `"table"`, `row_id`, `"column"`, `hlc`; PK (`org_id`, `"table"`, `row_id`, `"column"`). A change applies to a clocked column only when its clock is greater. RLS.

`org_sync_horizons` (`0003`): `org_id` PK, `horizon` bigint default 0. Pruning deletes changes with `hub_seq <= horizon` and records it; a reader below it gets `410 resync_required` and restores from `GET /v1/snapshot`. RLS.

The mirrored tables hold the Mac's synced rows, with the Mac's quoted camelCase columns. Every Mac column is nullable except the key, because the hub never enforces the Mac's referential or uniqueness rules; instead `TableSpec.parent` (`b4hub-core/src/change.rs`) skips a change whose parent row is missing. Each also has:

- `org_id`, `user_id` (uuid, not null, FKs), `device_id` (uuid, the last writer), `owner_device_id` (uuid not null, the device of the row's latest insert; `0003`), and `deleted_at` (timestamptz null; `0009`, D-089: a `delete` change sets it, a later insert clears it, every read skips such rows; never sent to clients).
- PK (`org_id`, key), an index (`org_id`, `user_id`), RLS.

| Table | Key | Created | Columns beyond the Mac's `0001` set, by migration |
| --- | --- | --- | --- |
| `connections` | `id` | `0002` | `environmentId` (`0004` as `projectId`, renamed `0018`), `models` (`0017`), `commands` (`0021`), `peerProfile`, `agentId`, `protocolRetiredAt`, `protocolRetiredReason` (`0024`). No `authMode` or `authHeaderName`: auth stays on the Mac |
| `threads` | `id` | `0002` | `environmentId`, `readTurnId` (`0003`; renamed `0018`), `userDeletedAt` (`0011`), `model`, `permission` (`0017`), `tasksSeenAt` text null (`0025`; phone-writable, clocked) |
| `turns` | `id` | `0002` | `openWork` integer null, `origin` text null (`0023`); index `turns_by_thread` (`org_id`, `user_id`, `threadId`) (`0013`) |
| `displayItems` | `id` | `0002` | index `displayItems_by_thread` (`org_id`, `threadId`) (`0028`) |
| `runtimeRequests` | `id` | `0002` | index `runtimeRequests_by_thread` (`0013`) |
| `backgroundTasks` | `id` | `0025` | `threadId`, `turnId`, `displayItemId`, `parentTaskId`, `runtime`, `kind`, `nativeId`, `stopHandle`, `status`, `endReason`, `title`, `details` jsonb, `stopRequestedAt`, `startedAt`, `endedAt`, `updatedAt`; indexes `backgroundTasks_by_user` and `backgroundTasks_by_thread`. Mac-written only; the same migration widens `notifications_sent.kind` to `request`, `turn` or `task` |
| `drafts` | `threadId` | `0002` | none |
| `environments` | `id` | `0003` as `projects`, renamed `0018` | `id`, `name`, `manual`, `createdAt`, `updatedAt` |
| `environmentFolders` | `id` | `0003` as `projectFolders`, renamed `0018` | `id`, `environmentId`, `path`, `createdAt` |
| `connectionUsage` | `connectionId` | `0010` | `reading`, `tokens` jsonb, `updatedAt` |
| `viewSettings` | `id` | `0019` | `arrangement`, `quietThreads`, `showArchived`, `updatedAt`, `density` (`0022`). Since `0020` each user's row is stored as `view:<userId>`; devices send and receive `view` and the hub maps the id. `0022` converted old `quietThreads` values and copied the `quietThreads` clock to `density` |

`0018` also rewrote the table and column names stored in `changes` (recomputing `value_bytes`) and `column_clocks`.

#### Entitlements and usage

Migration `0027` (D-424).

| Table | Migrations | Columns and keys | What a row is |
| --- | --- | --- | --- |
| `entitlement_assignments` | `0027` | `id` uuid PK; `org_id` FK `orgs` ON DELETE CASCADE; `user_id` uuid null FK `users` ON DELETE CASCADE; `key` text not null; `value` bigint null, CHECK `>= 0`; `expires_at` timestamptz null; `note` text null; `created_at` default now. UNIQUE NULLS NOT DISTINCT (`org_id`, `user_id`, `key`). RLS. `b4hub_app` may read and delete rows (deleting an account does), not insert or update them | one entitlement's value for a user, or for the whole org when `user_id` is null. A null `value` is unlimited; an expired row stays stored and does not apply |
| `user_usage` | `0027` | `org_id` FK `orgs` ON DELETE CASCADE; `user_id` FK `users` ON DELETE CASCADE; `stored_bytes` bigint not null default 0; `recounted_at` timestamptz null. PK (`org_id`, `user_id`). RLS | the bytes stored for a user across the eleven mirrored tables, soft-deleted rows included |

The hub's defaults are not in a table of their own: they are the `default_entitlements` row of `hub_settings` (below). The keys are a static list in `b4hub-core/src/entitlements.rs` (`history.servedDays`, `history.servedBytes`, `storage.retainedBytes`, `projects.count`, `projects.retainedBytes`), not constrained by SQL; a stored key the running build does not know is ignored with a warning, and `b4hub entitlements remove` or `defaults clear` can still clear it. A user's value is the first of: their own unexpired assignment, their org's, the hub's default, the key's fallback (32 for `projects.count`, 134217728 for `projects.retainedBytes`, unlimited for the other three).

`b4hub_row_bytes(jsonb)` is the one definition of "bytes stored": the length in bytes of the row's JSON text, called as `b4hub_row_bytes(to_jsonb(row))`. It counts every column of the row, the hub's own (`org_id`, `device_id`, `deleted_at`) included, and compression does not change it.

`meter_row`, an `AFTER INSERT OR UPDATE ... FOR EACH ROW` trigger on each of the eleven mirrored tables (`b4hub_meter_row()`), adds the row's size, or on an update the difference between its new and old size, to `user_usage` in the writing transaction. An update that leaves the size unchanged writes nothing there; an insert always does. There is no delete trigger, because only deleting an account removes a synced row and its usage goes with it.

**The rule for later migrations.** The trigger does nothing when `b4hub.org_id` is not set, which is how a migration runs. So a migration that changes synced rows must end by recomputing `user_usage` for them itself, lifting `FORCE` and putting it back, as `0027`'s own backfill does. This includes a migration that only adds a column: the new column is in every row's JSON text even when it is null, so every row grows. The recount (`b4hub-db/src/usage.rs`, `recount`), which every instance runs for every org when it starts, so on every deploy, and then daily, is the backstop: it corrects and logs what a migration left wrong, and until it runs the ceiling is checked against the wrong number.

`0027` begins with `SET LOCAL lock_timeout = '10s'`: it locks every mirrored table, and waiting behind a long statement would hold up all sync on that table. A lock not granted in that time fails the migration, which rolls back whole.

#### The recent window

Migration `0028` (D-426).

| Table | Migrations | Columns and keys | What a row is |
| --- | --- | --- | --- |
| `thread_window` | `0028` | `org_id` FK `orgs` ON DELETE CASCADE; `user_id` FK `users` ON DELETE CASCADE; `thread_id` text (no FK to `threads`); `last_activity` text not null default `''`; `transcript_bytes` bigint not null default 0; `served` boolean not null default true; `changed_seq` bigint null; `stated_transcript` boolean not null default false. PK (`org_id`, `thread_id`); indexes `thread_window_by_user` (`org_id`, `user_id`), `thread_window_withheld` (the same, WHERE NOT `served`) and `thread_window_changed` (`org_id`, `changed_seq`) WHERE `changed_seq IS NOT NULL`. RLS | what decides whether a thread's transcript is served, and the decision. The hub's own: neither synced nor metered. A thread with no row is served |

- `last_activity` is the newest of the thread's `createdAt`, its latest turn's `updatedAt` (greatest `createdAt`, then `id`) and its requests' greatest `updatedAt`, compared as text (`COLLATE "C"`) and never parsed. Deleted turns and requests do not count. The push path writes it (`b4hub-db/src/window.rs`, `refresh_activity`). Empty means unknown, which the rule counts as just inside the days.
- `transcript_bytes` is `b4hub_row_bytes` summed over the thread's `displayItems` rows that are not deleted. `window_item`, an `AFTER INSERT OR UPDATE ... FOR EACH ROW` trigger on `displayItems` (`b4hub_window_item()`), keeps it in the writing transaction, never below zero. `0028` measures no existing transcript. Until the first `recompute` of an organisation, a thread that existed before has no row, or a size that counts only what was written since.
- `served` is what pulls, snapshots and `GET /v1/threads/{id}/transcript` follow. `changed_seq` is the number of the last change devices are told of, from the sequence behind `changes.hub_seq`, so a pull reports it in order with the feed; it is null for a thread that was never withheld. `stated_transcript` is whether `transcript_bytes` was above zero then. A thread that stays withheld gets a new `changed_seq` when that stops being so, because devices were told whether it has a transcript. All three are written only under the org's push lock (`decide`), in each push and in the daily `recompute`.

**The rule for later migrations.** Like the metering trigger, `window_item` does nothing when `b4hub.org_id` is not set. A migration that changes `displayItems` rows or columns must end by recomputing `transcript_bytes` for the threads it touched, and one that changes `threads`, `turns` or `runtimeRequests` rows must end by recomputing `last_activity`, or leave it to the next `recompute`, as `0028` does. The daily `recompute`, which every instance also runs when it starts, makes the missing rows, corrects both numbers and logs each wrong `transcript_bytes`.

`0028` also begins with `SET LOCAL lock_timeout = '10s'`. It locks `displayItems`, `orgs` and `users` against writes, not reads, while it builds `displayItems_by_thread`. It fills no row: the first `recompute` does, and must have completed for every organisation before a history entitlement is set.

#### Notifications

| Table | Migrations | Columns and keys | What a row is |
| --- | --- | --- | --- |
| `push_tokens` | `0012` | `device_id` uuid PK FK `devices`; `org_id` FK; `token`; `environment` CHECK `sandbox`/`production`; `bundle_id`; `updated_at`; index on `org_id`. RLS | one APNs token per iOS device |
| `notifications_sent` | `0012`, `0013`, `0025` | `org_id`; `kind` CHECK `request`/`turn`/`task` (`task` since `0025`: a failed or lost background task, keyed `task:<id>`); `row_id`; `user_id`; `thread_id`; `reason`; `sent_at`; `withdrawn_at` null (`0013`). PK (`org_id`, `kind`, `row_id`); index (`org_id`, `sent_at`); partial index `notifications_sent_outstanding` (`org_id`, `thread_id`) WHERE `withdrawn_at IS NULL`. RLS | the at-most-once ledger of what the hub decided to notify about, and its withdrawal |

#### Hub-wide and relay

| Table | Migrations | Columns and keys | What a row is |
| --- | --- | --- | --- |
| `hub_settings` | `0006`, `0024` | `key` text PK; `value` jsonb; `updated_at`. `b4hub_app` may only read it | a hub-wide setting: `maintenance` while writes are paused; `client_protocol` (`{"minClientProtocol":1}`, inserted by `0024`), the client admission floor; `default_entitlements` (absent until an operator sets one), an object from entitlement key to a non-negative whole number or null for unlimited |
| `operator_actions` | `0029` | `id` uuid PK; `at` timestamptz not null default now; `operator`, `action` text not null; `org_id` uuid, `org_slug` text, `user_id` uuid, `username` text, all null (no FKs); `detail` jsonb not null default `{}`. Index `operator_actions_newest` (`at` DESC, `id`). `b4hub_app` has no privilege on it | one change an operator command made. It outlives the account it names. The hub never copies an account's email address into it; what the operator typed (their name, a reason, a note) is kept as typed |
| `hub_instances` | `0008` | `instance_id` uuid PK; `started_at`, `heartbeat_at`; `public_url` null | one running `serve` |
| `user_links` | `0008` | `user_id` uuid PK (no FK); `instance_id` uuid; `claimed_at`; index on `instance_id` | which instance serves a user's relay links (D-085) |

## 3. The phone's mirror

**What it is for.** The phone's offline copy of the account's synced rows, plus its own unsent edits. `MirrorStore` (`Sources/WorkspaceMirror`) is the only code that opens it; the iOS app reads and writes it, and the widget opens it read-only (`MirrorGlance`, `prepareReadOnly`). The file is `mirror.sqlite` in the flavour's App Group folder (`MirrorLocation`, D-125), opened with WAL, `synchronous = FULL`, foreign keys on, and a 5 s busy timeout.

### How migrations are applied

- `MirrorSchema.migrations` is an ordered list of statement lists keyed by the `PRAGMA user_version` each leaves behind; the current version is the last one, 15: 13 added background tasks, `threads.tasksSeenAt` and `syncState.snapshotOwed`, 14 `questionDismissals`, and 15 `threadWindow`.
- `MirrorStore.prepare` (`MirrorMigrations.swift`) runs the pending versions inside `BEGIN IMMEDIATE` transactions and sets `user_version`: versions up to 11 in one, with foreign keys on (version 7's renames rely on SQLite rewriting foreign keys), then the rest in another with foreign keys off (version 12 rebuilds `connections`), which runs `PRAGMA foreign_key_check` and fails on any bad reference.
- A file newer than the build, or a migration that fails, raises `needsRebuild(outboxEmpty:)`. A rebuild (only offered when the outbox is empty) deletes the file and starts fresh at the current version, carrying over only the link and the highest `deviceSeq` issued, so the phone keeps its device and never reuses a sequence number; the rows come back from the snapshot.
- The same D-178 rule applies in spirit: a version's statements are never changed once shipped; a change is a new version. No test pins them by hash.

### Tables (after version 15)

All tables are `STRICT`. Booleans are `INTEGER` 0 or 1 with a CHECK; JSON is `TEXT`. `ownerDeviceId` is the mirror's own column (the device of the row's latest insert), never set by a change.

| Table | Versions | Columns and keys | Differences from the Mac |
| --- | --- | --- | --- |
| `connections` | 1, 2, 3, 6, 7, 9, 12 | the Mac's `0001` columns; `ownerDeviceId`; `environmentId`; `models`, `commands` (JSON); `peerProfile`, `agentId`, `protocolRetiredAt`, `protocolRetiredReason`. `kind` CHECK includes `agentProtocol`. Version 12 rebuilt the table (copy, drop, rename) | no `localServers` FK; no `authMode` or `authHeaderName`; the machine-local columns arrive blanked |
| `threads` | 1, 2, 5, 6, 7, 13 | the Mac's columns: `environmentId` (no FK), `readTurnId`, `userDeletedAt`, `model`, `permission`, plus `ownerDeviceId`; `tasksSeenAt` TEXT null (13, when the owner last saw the thread's failed tasks). UNIQUE (`connectionId`, `nativeScope`, `nativeThreadId`); FK `connections` RESTRICT; indexes `threadsByConnection`, `threadsByEnvironment` | `environmentId` has no FK: the phone never refuses a thread whose environment has not arrived |
| `turns` | 1, 11 | the Mac's columns; `openWork` INTEGER null (null reads as 0), `origin` TEXT null; FK `threads` CASCADE; index `turnsByThread` | `openWork` nullable |
| `backgroundTasks` | 13 | the Mac's columns: `id` PK, `threadId` FK `threads` CASCADE, `turnId`, `displayItemId`, `parentTaskId`, `runtime`, `kind`, `nativeId`, `stopHandle`, `status`, `endReason`, `title`, `details` (JSON), `stopRequestedAt`, `startedAt`, `endedAt`, `updatedAt`; index `backgroundTasksByThread` (`threadId`, `startedAt`) | `turnId` and `displayItemId` have no foreign key, so a task is never refused because its step has not arrived; no UNIQUE on (`threadId`, `nativeId`) |
| `displayItems` | 1, 3 | the Mac's columns; UNIQUE (`threadId`, `sequence`); index `displayItemsByNativeId` (`threadId`, `nativeItemId`) for the relay's per-delta lookup | extra index |
| `runtimeRequests` | 1 | the Mac's columns; index `runtimeRequestsByThread` (`threadId`, `createdAt`) | index is on `createdAt`, the Mac's on `state` |
| `drafts` | 1 | `threadId` PK FK `threads` CASCADE, `text`, `updatedAt` | |
| `environments` | 2 (as `projects`), 7 | `id`, `name`, `manual`, `createdAt`, `updatedAt`, `ownerDeviceId` | |
| `environmentFolders` | 2 (as `projectFolders`), 7 | `id`, `environmentId` FK CASCADE, `path`, `createdAt`; index `environmentFoldersByEnvironment` | `path` is not UNIQUE |
| `connectionUsage` | 4 | `connectionId` PK FK `connections` CASCADE, `reading`, `tokens` (JSON), `updatedAt` (nullable) | `updatedAt` nullable |
| `viewSettings` | 8, 10 | `id` PK (`view`), `arrangement`, `quietThreads`, `showArchived`, `updatedAt`, `density`, all nullable | No current build reads or sets `density` (since D-298) or `quietThreads` (since D-347); the columns, their clocks and the trigger's list stay. |
| `devices` | 2 | `id` PK, `name`, `platform`, `lastSeenAt`, `revokedAt` | the hub's device list, not the Mac's `devices` |
| `columnClocks` | 2, 7 | `table`, `rowId`, `column`, `hlc`; PK (`table`, `rowId`, `column`) | same shape as the Mac's |
| `outbox` | 2, 7 | `deviceSeq` INTEGER PK; `hlc`; `table`; `rowId`; `op` CHECK `insert`/`update` (the phone never deletes); `column` null; `value` null (JSON) | the phone's equivalent of the Mac's `changes`, holding only its own unsent edits |
| `syncState` | 1, 2, 13 | one row (`id` = 1): `cursor` (the hub feed position), `link` (JSON `MirrorLink`: hub URL, device id and name, `tokenRef`, org, user), `lastDeviceSeq` (high-water mark), `refusedUploads`, `snapshotOwed` (13: set for a file upgraded after it pulled, until `applySnapshot` succeeds) | the Mac keeps this in `hubLink` |
| `questionDismissals` | 14 | `requestId` PK, `threadId`, `createdAt` | dismissals of Codex questions waiting for the Mac to take them. Local, never synced |
| `threadWindow` | 15 | `threadId` PK FK `threads` CASCADE; `served`, `hasTranscript` INTEGER not null; `fetchOwed` INTEGER not null default 0 | one row for each thread whose transcript is not all here: withheld by the hub (`served` 0), or served again and still to be fetched (`fetchOwed` 1). No row means the transcript is the mirror's. The row goes when the fetch ends. Written from the hub's `window`, never put in `outbox`; a snapshot replaces it |
| `undecodableRows` | 1, 7 | `table`, `rowId`; PK both | rows this build cannot decode, for diagnostics |

The Mac-only tables (`localServers`, `settings`, `usageReadings`, `tokenUsage`, `threadDeletes`, `appFolders`, `hubLink`, the `protocol*` tables) have no mirror.

## 4. How the three relate

**What syncs.** The coordinator syncs eleven tables (`WorkspaceDatabase.syncedTables`): `connections`, `environments`, `environmentFolders`, `threads`, `turns`, `displayItems`, `backgroundTasks`, `runtimeRequests`, `drafts`, `connectionUsage`, `viewSettings`. The hub's `TableSpec` list holds the same eleven (D-304); `MirrorSchema.syncedTables` names the same eleven, `backgroundTasks` included (mirror schema 13, D-308). Everything else is local to its store.

**Mac to hub.** The trigger writes every change to the Mac's `changes`. `HubSync` sends unsynced rows in `seq` order through `SyncFilter` (`Sources/Coordinator/HubSync/SyncFilter.swift`), which drops non-synced tables, blanks `authReference`, `localServerId` and `target` on a `connections` insert and never sends updates of them or of `authMode`/`authHeaderName`, hashes a `nativeScope` containing `/` to `scope:<16 hex>`, and truncates payloads over 1 MiB. The hub appends to its `changes` (idempotent on `device_id`, `device_seq`), applies each change to its mirrored table if the parent exists and, for clocked columns, if the clock is greater, and answers `acceptedThrough`; the Mac then marks those rows `synced`.

**Hub to devices.** Both the Mac (`HubPull`) and the phone pull `GET /v1/changes?after=<cursor>` by `hub_seq`; the Mac keeps its cursor in `hubLink.cursor`, the phone in `syncState.cursor`. The Mac applies remote changes with `b4app.replaying = 'on'` (so they are not logged again) under the remote-apply lock, merging clocked columns against `columnClocks`. A cursor below `org_sync_horizons.horizon` gets `410 resync_required` and restores from `GET /v1/snapshot`.

**The recent window.** Pulls and snapshots leave out the `displayItems` of a thread that `thread_window` does not serve, and say so in `window` (`Hub/API.md`, *The recent window*). The phone then deletes its copy, and fetches it from `GET /v1/threads/{id}/transcript` once the thread is served again. The Mac ignores `window`: it holds every transcript. What a phone reads of a withheld thread from the Mac (`thread.history`) is written to no store.

**Phone to hub.** The phone writes its edits to its rows and to `outbox` (only the columns in `SyncColumns.phoneWritable`: on `threads` `title`, `pinned`, `archived`, `readTurnId`, `userDeletedAt`, `model`, `permission`, `tasksSeenAt`; `environments.name`; all of `drafts`; all of `viewSettings`), pushes them with `deviceSeq`, and the hub refuses any other column (`column_not_writable`, `Hub/crates/b4hub-core/src/writable.rs`).

**Clocks and ownership.** Clocked columns (`SyncColumns.clocked`, the phone-writable ones plus `threads.environmentId`) merge last-writer-wins by `hlc` in all three stores (`columnClocks` on the Mac and phone, `column_clocks` on the hub). `threads.userDeletedAt` is never cleared (`SyncColumns.neverCleared`). Columns written only by the owning Mac (`commands`, `openWork`, `origin`) are not clocked. A row's owner is the device of its latest insert (`owner_device_id` on the hub, `ownerDeviceId` in the mirror on `connections`, `threads`, `environments`); the Mac re-announces its rows when its device changes (`hubLink.ownedAs`, D-184).

**Where the stores differ.** The hub never hard-deletes a synced row (`deleted_at`, D-089); the Mac and phone delete. The hub keeps one `viewSettings` row per user as `view:<userId>` while devices see `view`. `turns.openWork` is not null on the Mac and nullable on the hub and phone. The hub and mirror never enforce the Mac's foreign keys from `threads.environmentId`.

**Wire contracts.** The fixtures in `Tests/Fixtures/sync/` are decoded by both the Swift and the Rust tests; edit one only with both suites:

| Fixture | Covers | Read by (among others) |
| --- | --- | --- |
| `changes.json` | push and pull change rows across the synced tables | `WireTests`, `MirrorStoreTests`; `Hub/crates/b4hub/tests/changes.rs`, `b4hub-core/src/change.rs` |
| `conflicts.json` | clock merges and their expected results | `RemoteApplyTests`, `MirrorWritesTests`, `WireTests`; `b4hub-db/tests/changes.rs` |
| `agent-protocol.json` | `connections` rows of kind `agentProtocol` | `ProtocolPermissionTests`, `MirrorStoreTests`; `b4hub-db/tests/protocol_floor.rs` |
| `attention.json` | the attention bands and badge from rows | `AttentionTests`, `ActivityQueryTests`, `MirrorActivityTests`; `b4hub-db/tests/push.rs` |
| `push.json` | notification payloads and withdrawals | `HTTPHubAPITests`; `b4hub-core/src/push.rs` |
| `relay.json` | the relay's WebSocket messages | `RelayWireTests`; `b4hub-core/src/relay.rs` |
| `auth.json` | the sign-in and account routes | `AuthWireTests`; `b4hub/tests/auth_fixture.rs` |

`Hub/API.md` is the wire reference for the routes.

## Not determined from the migrations

- The vocabularies of `connections.status` and `authStatus`, `turns.status` and `submission`, `displayItems.role` and `type`, `runtimeRequests.kind`, and the Agent Protocol tables' `status` and `disposition` columns: SQL does not constrain them; the Swift types do.
- What reads the Mac's `devices` table apart from `saveDevice` and backup and restore.
- `0017` describes itself as unpublished and incomplete; its tables may still change before release, against the D-178 rule only once it has shipped.
