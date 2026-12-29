## 2026-12-28: Four local private beta workstreams

[Roadmap](../roadmaps/2026-12-26-B4run-projects.md) ·
[Decision D-400](../decisions/D-400-private-beta-projects.md) ·
[Operator rehearsal](../../Preview/README.md#rehearse-without-a-provider)

Used one physical Mac, two synthetic Hub Mac registrations for the same owner,
a loopback PostgreSQL cluster, an isolated Rust project companion, a Moto 5
server with two versioned buckets, Node 24.20 and a pinned Docker build
image for Release Team. No live deployment credentials or hosted services
were required.

### Results

1. **Workspace onboarding.** Scripted US workspace discovery and inventory
   reads confirmed the selected UUID and rejected a mismatched tenant.
   Test doubles covered approval, canceled prompts, account changes,
   credential replacement, failed deletion and retry. Verified the CLI help
   for connect, workspaces, verify, disconnect, writer and handoff.
2. **Private preview.** The first Mac backed up 11 files at generation 1,
   then enabled previews for an edited generation 2. The second Mac restored
   the original after the source fixture was removed. The worker recovered a
   missing observation, coalesced edits and replaced the preview at generation 4.
   It rebuilt generation 2 on a new server and replayed the same rollback ID
   without submitting twice. Source stayed at generation 4. Three reservations
   consumed the synthetic 30-cent limit. Another request was refused. Pausing
   advanced the head to 5 and removal left zero outstanding servers.
3. **Writer transfer.** The second Mac restored the latest saved files. Release
   advanced the head to 6 and claim to 7. A pause by the original Mac failed.
   The new writer restarted from a stopped journal, explicitly resumed at 8
   with previews off and paused at 9. Tests also exercised stale bases, revoked
   writers, edits during approval and a lost reply.
4. **Disaster recovery.** The drill verified the private bucket flags, refused
   to overwrite a live project, removed all source object versions and project
   rows in the fixture and refused a bad checkpoint digest. A pinned vault
   version recovered 14 objects, five saved generations and three primary jobs
   including a rollback. The oldest and latest files, history and full worker
   ledger matched. The recovered head was 10 with the writer released.
   A second checkpoint could not expire the fresh original. The 30-day
   threshold and deployment evidence checks used isolated unit tests.

### Checks and limits

- Strict Swift formatting passed. The focused run passed 470 tests across
  42 suites. Six opt-in checks were skipped. The two project acceptance
  checks ran separately in the local rehearsal.
- Rust 1.93.1 formatting and Clippy passed. Three unit tests and 22 integration
  tests passed including a prior-schema upgrade and retry.
- Node passed 71 default checks. The two opt-in paths ran separately in six
  Docker checks and the integration rehearsal.
- Native signed prompts, real Keychain migration, physical Mac handoff, live
  LangSmith inventory and billing, production rollback and cloud access policies
  still need separate verification. The provider in this drill was simulated.
