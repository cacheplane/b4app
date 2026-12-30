## 2026-12-29: Self-service private beta

[Decision D-416](../decisions/D-416-self-service-beta.md) ·
[Operator procedure](../../Preview/hosted/BETA.md) ·
[Remaining rollout gates](../roadmaps/2026-12-26-B4run-projects.md)

## What passed in the hosted rehearsal

- **Admission.** The isolated Ohio test stack used a fresh HTTPS endpoint,
  two pinned hosts, private encrypted PostgreSQL 17 and three versioned buckets.
  Readiness reported protocol 2 and current migrations. Unauthenticated phone
  and account queries returned 401. Signup, admin and account deletion were
  absent at the public edge.
- **Mac clients.** Two ten-minute invitations yielded separate Mac registrations
  for one synthetic account. The Swift harness exercised the actual HTTP client
  and project watcher. Generation 1 saved the sample with previews off.
  A single instruction edit queued generation 2. The reader verified both
  generations in History and recovered the edited files byte for byte.
- **Private preview.** The operator approved one project, workspace, pinned
  builder and editable path. The supervised worker restarted while the provider
  was deploying. It recovered the original receipt. Exactly one private
  deployment was present in b4run. The requested revision matched both latest
  and active IDs. Owner and peer discovery verified three assistants, and
  anonymous discovery was denied. No model key went to the worker and no
  inference was attempted.
- **Recovery.** An operator snapshot of the database and referenced source
  versions went into a separate vault outside both runtime roles. A fresh local
  restore verified 34 tables and 12 source objects with the vault and private
  receipt. The restore command removed its temporary database and files.
- **Phone and pause.** The Swift status client read generation 2 as ready.
  Restarting the web container preserved both registrations and the saved
  head. The writer then paused. The phone client read generation 3 as disabled
  with a fresh status code. Both sessions ended. The isolated B4 Status app
  built and launched on an iPhone 17 Pro simulator with iOS 26.5 and the same
  service address. Only the initial screen was observed in Simulator.
- **Provider cleanup.** A status check after client pause reported zero
  outstanding and zero unconfirmed servers. The removal receipt matched the
  project. Explicit drain reconciled three companion records. A separate
  inventory confirmed zero deployments and zero tracing projects in b4run.
- **Cost.** The advance estimate was under $2 for up to four hours. The
  worker reserved 15 cents against one submission with a 30-minute lease.
  CloudFormation reported deletion 18 minutes after creation began.
  Neither the estimate nor admission ledger is a provider invoice.
- **Independent teardown check.** The first read-only audit still found one
  automated RDS snapshot. We repeated the audit until it confirmed removal
  of the snapshot, automated backups, database, both hosts, volumes, roles,
  alarms, API, load balancer and all three buckets. The original disk IDs
  and RDS-managed secret also returned explicit absence. No production
  resources, shared demos or public DNS entries were changed.

## Scope

This was an automated exercise with two registrations on one computer.
An operator created the invitations and authorized the single eligible
project. There was no external download, physical second Mac, camera scan,
real-user onboarding study, regional outage, arbitrary project authorization
or ongoing hosted service. The API hostname expires with the stack.
Use a new pinned build for any subsequent trial.
