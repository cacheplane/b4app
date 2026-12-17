## 2026-12-15: Agent Protocol 0.15.9 candidate import

**Staged, live acceptance blocked.** This refresh follows [D-240](../decisions/D-240-agent-protocol-client-foundation.md)
and [D-285](../decisions/D-285-agent-protocol-candidate-qualification.md). It supersedes the
SDK input in the [earlier A10 record](2026-12-12-agent-protocol-candidate-qualification.md).
Production minimum 1 and the execution gate are unchanged.

### 2026-12-16 published 0.15.10

The [fixed release](https://github.com/cacheplane/b4run/pull/1170) at
`d665fb556d15e30a0ff46cdd61e61514cbf07c77` supersedes the 0.15.9 inputs below.
All 21 public npm archives matched the [sealed packages](https://github.com/cacheplane/b4run/actions/runs/49926138634/artifacts/17060322273)
in size, SHA-256, SHA-512 and npm integrity. The publishing job timed out reading
the AG-UI archive. A separate download verified it along with the other 20.
See the [release checks](https://github.com/cacheplane/b4run/actions/runs/49935321256).

The runtime lock changes only the ten B4 packages. The SDK schema and corpus
are unchanged. The managed runtime test requests Stop during a tool call and
checks the interrupted run after restart. The Swift probe also rejects a
successful completion after a cancellation acknowledgement as evidence of
interruption. Live provider, authenticated remote and device checks remain open.

### 2026-12-16 npm follow-up for 0.15.9

The [version PR](https://github.com/cacheplane/b4run/pull/1131) merged at
`1b81701bdd858cd17e4bffb43f694e0a73fe7c4a`. The npm packages supersede the
staged archives below. The schema and corpus match the published SDK byte for
byte. All ten B4 lockfile entries match the verified public package integrities.

The [managed runtime job](https://github.com/cacheplane/b4app/actions/runs/49775596690/job/153345277785)
passed all 14 tests on `bd739f0c`. It uses the released CLI, SQLite and a simulated
provider through the thread stream and commands API. It covers streaming,
allowed and denied tools, restart recovery and explicit failure on unmatched
requests. It does not establish live provider or device acceptance.

The [published harness](https://github.com/cacheplane/b4run/actions/runs/49766156335/job/153342976643)
failed strict TypeScript declaration checking in the SDK. npm publication succeeded.
GitHub release completion is blocked. The [source repair](https://github.com/cacheplane/b4run/pull/1169)
cannot change 0.15.9. Keep activation gated pending release recovery and A10 evidence.

### Original staging record

### Inputs and checks

- App baseline `7ae102d1320ad086a97ac9f4b1ee23b9ffc18229`.
  [L2](https://github.com/cacheplane/b4run/pull/1166) merged at `1f8d1c489c44baa592f17d73be9eb646ab850dc8`.
  The [version proposal](https://github.com/cacheplane/b4run/pull/1131) at
  [347cf293d](https://github.com/cacheplane/b4run/commit/347cf293d27c19c7b3657ba2b046f43bab8c3920)
  is unpublished. All 21 B4 packages are stamped 0.15.9.
- The isolated B4.run rehearsal passed the build, pack checks, TypeScript tooling,
  both generated starter checks, native framing and SQLite Store round trip.
  The Inspector build raised a Next.js warning before passing on retry.
  Cross-repository qualification exited nonzero against the previous SDK and runtime lock.
- The [SDK archive record](../../Tests/B4AdapterTests/Fixtures/agent-protocol/sdk-agent-protocol-artifact-manifest.json)
  identifies the original tarball. The [import manifest](../../Tests/B4AdapterTests/Fixtures/agent-protocol/manifest.json)
  records both member hashes and the refresh command. The corpus is unchanged.
  The schema now specifies optional pending webhook limits, Store filter, managed
  namespace, approval version and receipt retention. The decoder checks these
  when present, preserves unknown fields and continues to accept omitted fields.
- The private candidate runtime lock has SHA-256
  `fba0b96eeb1f89ba29ecab0f31908652cff6098c81699ba4e26623c4fafec55d`.
  All ten B4 dependencies match the candidate archive identities. This covers
  dependency resolution only. The managed integration lane still runs the
  published 0.15.8 lock with a simulated provider.

### Packed server follow-up

The upgrade lock above installed but the CLI could not resolve LangGraph. A fresh
private install of the same archives started. In a B4.run loopback probe with
a simulated provider, the server emitted `started`, `running` and `completed`.
The B4 fixture now includes `running` and the candidate probe treats both active
states as nonterminal. It still requires the correlated completion or interruption,
lookup and recovered state. The server probe also observed a cancellation
acknowledgement followed by success. Keep interruption qualification blocked
until a matching candidate proves the interrupted outcome. No live provider or
app acceptance follows from this server-only exercise.

### Remaining evidence at staging

Run the client against the exact packed server in the managed test environment.
The existing integration fixture uses the earlier streaming dialect. Qualify the
standard client path and retain the old baseline until the coordinated cutover.
Repeat affected checks on any change to the proposal, client or archives.
Real model-backed local and authenticated remote checks, packaged Mac and
physical phone flows with the staged hub, and published integrity remain open.
