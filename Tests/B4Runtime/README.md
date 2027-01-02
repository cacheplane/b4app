# B4 runtime integration checks

Run the real published B4 CLI against the pinned `@copilotkit/aimock` provider fixture:

```bash
npm ci --prefix Tests/B4Runtime --ignore-scripts --no-audit --no-fund
npm test --prefix Tests/B4Runtime
```

Requires Node.js 24 or newer. The tests exercise model routing and streaming, tool calls and provider requests, continuation after stopping and restarting the same project/thread, strict failure for an unmatched fixture, and the UI fixture owner's lifecycle. They use a private temporary project and SQLite database, loopback-only aimock, and a dummy OpenAI credential; no paid provider is called and no owner app or project is used.

Before the first start, the fixture runs `b4 typegen` in the temporary project. The tool test inspects the schemas sent to the provider. Both lookup tools must require a string `query` and reject extra properties. Restarts reuse the same generated files.

The runtime and owner tests use the Agent Protocol. They subscribe to `/threads/{thread_id}/stream` before submitting `run.start` for `/chat#agent`, then check the lifecycle event against `/runs/{run_id}`. The first text delta must arrive while the thread is busy. A separate test requests Stop on the first nonempty delta and checks for a partial reply, a settled `user_stop` and exactly one provider request. For a refused tool, the stream reports the reason and `/threads/{thread_id}/history` records the matching tool message with a denied step.

The trial writes synthetic diagnostics under `.build/B4Runtime/`, uploaded by CI for seven days. Runtime checks alone do not verify UI promotion or an installed app.

The macOS UI smoke driver creates an owned private `0700` directory directly under `/tmp` named `b4smk-*`, then launches `node Tests/B4Runtime/owner.mjs <directory>` with an environment allowlist. The owner publishes `b4-runtime.json` by atomic rename with initial id `startup`, state `ready`, B4 `url`, aimock `modelURL`, temporary `projectPath`, sanitized provider `requests`, and actual `toolCalls`. Only synthetic request bodies are retained; credential headers are omitted.

Write one JSON command per stdin line: `{"id":"operation-id","command":"stop"}`, `start`, or `snapshot`. Each completed command publishes the same id. Stop closes B4 alone; start reuses its project, native database and endpoint; snapshot changes no lifecycle state. The separate `smoke-ui-stream` fixture uses 4-character chunks and 1000 ms latency to expose pending UI state.

Closing stdin or sending SIGTERM cancels startup/current readiness polling, serializes cleanup with any active command, and closes both owned servers. The final manifest reports `stopped`; malformed/unknown commands, startup failures and cleanup failures report `failed` with an `error` and a nonzero exit. The owner preserves `b4-artifacts/{b4.log,provider-requests.json,tool-calls.json}` before removing its inner temporary project. The driver owns removal of the outer directory after collecting artifacts.

## Coordinator qualification

Run this opt-in check from the app root on macOS. It starts the published server with aimock, runs only the Swift coordinator probe and checks the provider and tool counts. The Swift test uses an isolated workspace, simulated account and the local coordinator bundle identity. It checks streaming, reopening without resending, interruption during a held tool and interactive permission decisions. Only this fixture enables prompts for the guarded tool. The ledger must contain one approved call and no denied call.

The coordinator check places a loopback proxy in front of the published server. It refuses Thread commands and both Thread stream methods, returns 503 on the first Run stream and withholds the first successful permission continuation response. It requires reattachment, exactly six Run submissions and a durable receipt for each answer. The separate Node runtime and owner tests above continue to exercise Thread compatibility.

```bash
./Scripts/fetch-postgres.sh
npm ci --prefix Tests/B4Runtime --ignore-scripts --no-audit --no-fund
swift build --build-tests --disable-automatic-resolution --jobs 4
node Tests/B4Runtime/check-coordinator.mjs
```

For an approved live check, start a disposable loopback server with a live model on `/chat#agent` and only the [fixture lookup tool](project/src/app/chat/tools/fixture_lookup.ts) allowed. Keep provider credentials in the server. Set its `B4APP_FIXTURE_TOOL_LOG` to a fresh absolute path ending in `/tool-calls.jsonl` inside a private temporary directory. Give the test the same path as `B4APP_COORDINATOR_TOOL_LOG`, set `B4APP_COORDINATOR_URL` to `http://127.0.0.1:<port>` and run `B4APP_COORDINATOR_CHECK=live swift test --skip-build --filter coordinatorAgainstPublishedB4`. The test releases the tool after requesting Stop.

For the separate streaming probe, use a fresh route that replies directly to the greeting and emits a short text preamble before calling the tool for the counting request. Set `B4APP_LIVE_B4_URL` to the loopback URL and run `B4APP_LIVE_B4_AGENT_ID='/chat#agent' swift test --skip-build --filter streamsInterruptsAndReopensAgainstARealServer`. A single final model step may finish naturally before interruption. Shut down each server and discard its private project after use.

The streaming probe requires both server-sent events and WebSocket upgrades. It subscribes before the first start, disconnects after the started event and reconnects after HTTP confirms success. The new socket must replay running and completed in order for the same generation and run. The second turn still checks interruption and recovery.

For remote qualification use a disposable HTTPS endpoint with a valid certificate and an exact catalog ID. Provide `B4APP_LIVE_B4_URL`, `B4APP_LIVE_B4_AGENT_ID` and the short-lived runtime bearer `B4APP_LIVE_B4_SECRET` through the test process environment. Keep the provider key on the server. Run the same Swift filter. Separately use [the server transport probe](https://github.com/cacheplane/b4run/tree/main/test/agent-protocol#authenticated-https-and-wss) on a tool-free route to verify rejected credentials before upgrade. Record the deployed revision, provider and ingress evidence separately. Loopback success leaves the remote gate open.
