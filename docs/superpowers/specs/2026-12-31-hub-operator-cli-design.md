# Hub operator command line: design

Date: 2026-12-31. Third of the projects that take the hub to "ready for the first people who sign in". It follows entitlements and metering (D-424) and the recent window (D-426) and is stacked on them.

## Intent

The operator of a hub can do everything an account needs from `b4hub` in the admin task, with no database shell: find an account, see it, control its devices and sessions, suspend and resume it, delete it, and see what operators did. Every command can print JSON, so a script or a later console can build on the commands instead of on SQL.

The customer console (org settings, teams, billing, analytics) is deferred. Memory and learning research comes before it. Neither is designed here.

## Goals

1. Find an account without knowing its org slug and username.
2. Show one account in one place: who it is, how it signs in, its devices, usage, limits, and whether it is suspended.
3. List a user's devices, revoke one, and sign a user out everywhere.
4. Suspend and resume a user or a whole org. A suspended account keeps all its data.
5. Delete an account as the operator, with the same effect as the person deleting it in the app.
6. Record every operator change: who, when, what, to whom.
7. Print JSON with `--json` from every command that reports something: all but `serve`, `migrate`, `seed`, `enroll` and `prune`, which accept the flag and ignore it.
8. Refuse a history limit until the affected transcripts have been measured, and stop `defaults clear` claiming it cleared a default that was not set.

## Non-goals

- A web console, roles, teams, invitations, billing, analytics.
- Hub status (instances, connected devices, push delivery), data export, renaming an org or moving a user between orgs.
- Any change to the Mac or iPhone apps.
- A new way to reach the hub. Commands still run in the admin task (`Infra/scripts/admin-shell.sh <env> hub`).

## Anti-goals

- A suspension or deletion that removes synced data other than through the existing account deletion.
- A secret, token, token hash or passkey material in any output, text or JSON.
- A command that changes an account and leaves no record.
- A behaviour change on a hub whose operator suspends nobody.

## Constraints

- Protocol stays at 2. No client change ships with this.
- `users` and its children are under forced row-level security; `orgs`, `user_identities` and `device_tokens` are not. A search across accounts therefore reads tenant tables one org at a time, as `usage top` does.
- Operator commands connect as the owner role (`DATABASE_ADMIN_URL`). The serving role gets no access to the operator record.
- Frozen migrations are pinned by SHA-256; this adds 0029 and pins it.
- The admin task already holds the Apple sign-in secrets and `B4HUB_SECRET_KEY`, which operator delete needs to revoke at Apple.

## Approaches

**A. Extend the command line (chosen).** New `accounts`, `devices` and `operator` command groups beside `entitlements`, `usage` and `window`, sharing one report type that renders text or JSON. Suspension is two nullable columns checked where a session is looked up. Smallest change; reuses the admin task, the owner connection and the existing signals between instances.

**B. An operator HTTP API on the hub, with the command line as its client.** Reachable without an AWS shell and a natural base for a console, but it needs operator sign-in, authorisation and a network boundary that do not exist. Deferred with the console; `--json` keeps the door open.

**C. SQL runbooks.** No code, but it is the database shell this project exists to remove, and it leaves no record.

## Design

### Commands

`--json` and `--operator <name>` are global. `B4HUB_OPERATOR` supplies the operator when the flag is absent.

```
b4hub accounts list [--org <slug>] [--limit <n>]
b4hub accounts find <text>
b4hub accounts show --org <slug> --user <username>
b4hub accounts suspend --org <slug> [--user <username>] --reason <text>
b4hub accounts resume --org <slug> [--user <username>]
b4hub accounts sign-out --org <slug> --user <username>
b4hub accounts delete --org <slug> --user <username> --confirm <username>
b4hub devices list --org <slug> --user <username>
b4hub devices revoke --org <slug> --device <id>
b4hub operator log [--org <slug>] [--user <username>] [--limit <n>]
```

- **find** matches `<text>` case-insensitively as a literal substring of a user's email, username or display name, an Apple identity's email, an org's slug or name, or a device's name, and exactly against a user, org or device id.
- **show** prints the user, org, sign-in methods (kind, Apple email, created, last used), devices, stored bytes, effective entitlements with their source, and the suspension with its reason and whether it comes from the user or the org.
- **sign-out** deletes every session token of the user. Devices stay registered.
- **devices revoke** has the effect of the person revoking that device in the app.
- **delete** requires `--confirm` to equal the username. It revokes the account's Apple tokens, then deletes it, exactly as `DELETE /v1/me` does. If Apple cannot be reached nothing is deleted and the command fails.

### Suspension

`users` and `orgs` each gain `suspended_at` and `suspended_reason`. An account is suspended when its user or its org is. Resuming a user inside a suspended org leaves it suspended.

While suspended:

- Every authenticated request answers 403 `account_suspended` with the message "this account is suspended". The token stays valid, so nobody is signed out and nothing has to be re-enrolled after a resume.
- A relay upgrade is refused the same way, and the account's open links are closed with a close the apps retry. Their retries are refused until the account is resumed.
- Sign-in still succeeds and yields a token that is refused like any other.
- Nothing is deleted or withdrawn. The daily recount and recompute still run.
- The person cannot delete the account from the app; the operator can.

`suspend`, `resume`, `sign-out`, `devices revoke` and `delete` ask every instance to re-check the affected users' links through the existing link signal, so a change takes effect within the signal's delivery, and within a minute if the signal is lost.

### Operator record

A new table `operator_actions`: when, operator, action, org id and slug, user id and username, and a JSON detail. It has no foreign keys, so a record outlives the account it names. The hub never copies an account's email address into it, but what the operator types (the operator name, a suspension's reason, an assignment's note) is recorded as typed. The serving role cannot read or write it.

Every command that changes an account or a limit requires an operator name and writes one row after the change succeeds: `accounts suspend / resume / sign-out / delete`, `devices revoke`, and `entitlements assign / remove / defaults set / defaults clear`. If the row cannot be written the command says the change was made but not recorded and exits non-zero. `maintenance`, `protocol`, `seed`, `enroll`, `prune`, `usage recount` and `window recompute` are not recorded here.

### JSON

Every command except `serve`, `migrate`, `seed`, `enroll` and `prune` builds one report that renders as today's text or, with `--json`, as one JSON document on stdout with camelCase keys. Those five accept `--json` and ignore it. Errors stay on stderr with the same exit status. A command that partly fails (`usage recount`, `window recompute`) still prints its report as valid JSON.

### Guards

- `orgs` gains `window_recomputed_at`. `window::recompute` sets it. Orgs created after this migration start measured, because the trigger from 0028 has counted every transcript row they ever had. `entitlements assign` of a finite `history.servedDays` or `history.servedBytes` is refused when the org has never been recomputed; `entitlements defaults set` of one is refused while any org has not. The message names the `window recompute` command to run.
- `entitlements defaults clear` for a key with no default says so and changes nothing.

## Parts

- **Migration 0029**: the two suspension column pairs, `orgs.window_recomputed_at`, `operator_actions`.
- **Database crate**: suspension, the session state that distinguishes suspended from ended, account search and summary, sign-out everywhere, the operator record, the recompute marker.
- **Hub service**: the `account_suspended` error, the extractor, enrolment and relay admission, the link re-check.
- **Command line**: the report type and `--json`, the operator name, the three command groups, the guards.
- **Docs**: `Hub/API.md`, `docs/schema.md`, `Infra/README.md` (a new accounts runbook and runbook 14), a decision record, a verification record, `docs/milestones.md`.

## Left to the builder

Text layouts, JSON field names beyond camelCase, module boundaries inside the crates, and the close used for suspended links, provided the apps' existing rules retry it.

## Verification

Hub tests, format and clippy. The live gate (suspend, resume and delete a throwaway account on the test hub with a real Mac and phone attached, and how the apps present a suspended account) needs the owner and is recorded as not run.
