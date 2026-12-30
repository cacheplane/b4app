## 2026-12-30: Prepare project sync on the existing test Hub

[Decision D-422](../decisions/D-422-existing-beta.md) ·
[Review procedure and estimate](../../Preview/hosted/INTEGRATION.md) ·
[Rollout gates](../roadmaps/2026-12-26-B4run-projects.md)

### Read-only checks

The Ohio test profile identified one active Hub service. The live health
and backup checks returned no alerts for the scheduled UTC day. The
integration check found two subnets, private RDS and the expected existing
HTTPS default action with the new paths available. This establishes
baseline health only. No project task ran in AWS.

### Local evidence

- The focused Swift run completed successfully across 22 suites. Swift
  reported 172 tests and flagged three opt-in acceptance cases as skipped.
  The tests covered approval and refusal, the exact shared origin,
  rehearsal controls, the phone code round trip, status, handoff and
  sign-in separation. The compiled CLI prints the project consent flag.
- The ordinary preview suite passed 99 tests with four optional skips.
  The separate local supervisor run below included its database cases.
- The separate `Preview/test/rehearse.py` drill ran the two local Swift
  acceptance cases on one Mac. A second synthetic registration restored
  the first generation while generation two stayed current. Three isolated
  Docker builds exercised replacement and rollback with a simulated
  provider. Release, claim, stale-writer rejection, restart and pause
  succeeded. Recovery restored 14 objects, five saves and three receipts.
- The Linux ARM64 shared-web image built locally. Its non-root runtime
  loaded storage and validated Caddy. With networking disabled, a read-only
  container served the correct marker and restricted routes using the real
  object handler and a stub account endpoint. No image was pushed.
- The Rust companion passed three unit tests and 25 registry tests on
  disposable PostgreSQL, plus Clippy with warnings denied. The registry
  accepted an exact retry and rejected a different account, writer,
  project, terms and source. Two synthetic Mac registrations covered
  handoff and recovery.
- All eleven supervisor tests passed with the local-only flag. The launch
  probe checked real anonymous responses from the local object and Hub
  listeners. Storage returned HTTP 400 and the Hub returned 401. The Release
  Team test used the real project HTTP endpoint, object gateway and
  restricted database role. It used simulated S3, build output and
  LangSmith. The locally regenerated CLI package matched the reviewed
  stage digest. A missing publication observation and replacement test
  key recovered the same server. One edit replaced it and an over-budget
  edit kept the backup. Pause, closed consent and empty provider inventory
  were verified.
- All three disabled templates passed local CloudFormation schema checks
  for Ohio using synthetic metadata.
- The database setup test used PostgreSQL 17 on a disposable Unix socket.
  It rejected that target. The success and rollback checks substituted
  the local transport for the remote TLS and port checks. They exercised
  the actual role, schema, grant and closure statements. Five opt-in
  restore tests used local PostgreSQL. The recovery operator has no
  permission to export shared account data as a disposable trial.
- On Xcode 26.6 the first disposable simulator failed during setup migration.
  A fresh iPhone 16 simulator on iOS 26.5 linked the app and exposed two
  problems with secure input during SwiftUI layout. The app now holds a
  scan in a short-lived reference and tracks the native field being edited.
  All four UI tests passed with no skips. The harness covered manual entry,
  synthetic QR, large type, simulated protected-data loss, offline recovery,
  revocation and explicit removal. Both temporary simulators were deleted.
- The unsigned Release status app linked for arm64 iOS devices. Its bundle
  used the test Hub origin and the separate `com.cacheplane.b4app.hosted.status`
  identity. The device build contained no test harness controls.

### Open gates

A signed installation, physical camera and lock, spoken VoiceOver,
real network transitions, iPad, two physical Macs and observed
unaided onboarding remain unverified. Validate ECS startup, IAM,
independent project recovery and cleanup before inviting testers.
Activation, paid resources and credential storage need approval.
There was no hosted database write, provider deployment, new environment,
app distribution or production change.
