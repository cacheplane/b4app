## 2026-12-12: Agent Protocol A10 candidate qualification

**Blocked for live acceptance.** The staged SDK evidence is reproducible from the checked-in files. The corresponding executable candidate has not been supplied. [D-285](../decisions/D-285-agent-protocol-candidate-qualification.md) keeps runtime execution and production activation gated.

### What was checked

| Input | Evidence |
| --- | --- |
| B4app and hub baseline | [e4160e1d](https://github.com/cacheplane/b4app/commit/e4160e1df33b40542950b751fee58254e07adb69), [green main run](https://github.com/cacheplane/b4app/actions/runs/49071853080). The full Swift package suites, Rust hub, runtime integration, Debug app builds, macOS smoke and iOS simulator tests passed. The live test was skipped. |
| Client and hub | Project defaults 0.1.0 build 1, macOS and iOS deployment targets 26.0, Xcode 26.6 CI lane. Hub workspace 0.1.0, Rust 1.93.1. Store17, archive 4, Mirror12, Hub migration 0024. These describe source and CI. Signed builds and the target host versions are outstanding. |
| Wire | OpenAPI 0.1.6 and CDDL 0.0.20 at `455acf2eb2c55c634350f4c6a8da117d0ecfa7b1`, B4 v1. The [import manifest](../../Tests/B4AdapterTests/Fixtures/agent-protocol/manifest.json) records source hashes and the RunStream correction. |
| B4 source | SDK staging source `dbf3d0ac0f913586c1ab980ede41134a026c3817` and [B4 main](https://github.com/cacheplane/b4run/commit/521c8bae61d202db4104f22724e8e84e8795386f) have the same Git tree `6e977f7862e7ae7a5ba3107b58aa05a14f77fad6`. |
| Published integration lane | Node 24.20.0, CLI/core/SDK/langchain 0.15.8 and a simulated provider. The [lockfile](../../Tests/B4Runtime/package-lock.json) SHA-256 is `867e8b12366b1b5b6230715c857080f3dcd57bc3b7066bb0859c47f63bef9e19`. A shared version number cannot establish package identity. |

The [upstream route inventory](https://github.com/cacheplane/b4run/blob/521c8bae61d202db4104f22724e8e84e8795386f/packages/cli/src/lib/runtime-routes.ts#L15-L22) lacks the agents and runs roots. The [fetch handler](https://github.com/cacheplane/b4run/blob/521c8bae61d202db4104f22724e8e84e8795386f/packages/cli/src/lib/dev/runtime-fetch-core.ts#L2018-L2114) still exposes thread cancellation and the old run stream. A client expecting Agent discovery, Thread commands and exact Run cancellation cannot qualify against that host. No fallback was enabled.

### Managed client checks

[PR #285 CI](https://github.com/cacheplane/b4app/actions/runs/49076426889) passed all ten jobs on `ea6824f476f761dd660b5107673a553bdc1b5974`. The [package log](https://github.com/cacheplane/b4app/actions/runs/49076426889/job/150961813511) shows all four new checks ran and passed. The package suites reported 2,696 passes and 29 skips, excluding the separate database bootstrap invocation. The real-server check was among the skips. The hub reported 612 passes. This run covers the client test code. The subsequent milestone audit merge and this result entry change documentation only.

### Artifact verification

| Artifact | SHA-256 | Result |
| --- | --- | --- |
| [SDK pack record](../../Tests/B4AdapterTests/Fixtures/agent-protocol/sdk-agent-protocol-artifact-manifest.json) | `3c2ce413edee75ff1da59d79fa3d592e3ea32ba2e78bd2ac9aee4f55dd35dcb2` | Recomputed |
| Schema | `bcea770e7338cf3dbc3c47c5fa2078e802d3042d82e6173225ad6cbb6230c5fb` | Recomputed, 212880 bytes |
| Corpus | `37fb22423bcfd5eeee951f99f5365f4374d8ae85cc25950f8f308a70c3647248` | Recomputed, 224889 bytes |
| Unpublished SDK 0.15.8 tarball | `c01d03b78c91e29ace2ae0af0fe5eaf974b318e4e512c3b5fda188ca53ca44ce` | Recorded by the pack producer. The tarball was unavailable for independent hashing. |

The schema and corpus carry matching upstream, native source and correction records. `AgentProtocolArtifactTests` checks the files against both manifests. `B4CandidateTests` exercises the live test's client logic on a loopback fixture, including authenticated streaming, persisted public text, operation lookup, a second Run interrupted after a text delta, and re-reading the original successful Run. Generic refusal precedes thread creation. Remote authentication refusal requires no network access.

### Remaining acceptance work

1. Complete the [server bindings](https://github.com/cacheplane/b4run/blob/521c8bae61d202db4104f22724e8e84e8795386f/docs/superpowers/plans/2026-11-05-agent-protocol-bindings-consumers.md) and obtain the [L2 manifest](https://github.com/cacheplane/b4run/blob/521c8bae61d202db4104f22724e8e84e8795386f/docs/superpowers/plans/2026-11-05-agent-protocol-release.md#L44-L53). Verify the candidate commits, all package checksums, protocol assets, installed project pins and host profiles in isolated directories. Recheck affected evidence when any input changes.
2. Run the [opt-in check](../../README.md#agent-protocol-live-check) on the packed local provider-backed server and an authenticated HTTPS deployment. Record each target separately. Check actual execution of the named live test. A skipped test cannot count. Keep secrets, grants, endpoint details and transcripts out of evidence.
3. Exercise GUI and CLI streaming, rich activity, once/always/deny, active and paused Stop, continuation, dropped acknowledgement, reconnect and server/coordinator restart, key rotation, retained history and generic limits. Verify redaction in viewer, sync and diagnostics.
4. On the packaged Mac and physical phone, record OS and build identities and the staged hub image. Verify v1 refusal, existing unrelated sync through restart, deferred retirement, refusal of a first v1 join with local protocol data, and a v2 transition without lost changes. Check the old-client fence and existing connections. Keep beta and release evidence separate from CI builds.
5. Append the signed-off results before requesting the separate publication and production decision. The [A10 plan](../superpowers/plans/2026-11-05-b4app-agent-protocol.md#a10-real-candidate-qualification-and-decision-records) remains open.
