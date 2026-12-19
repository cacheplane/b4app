## 2026-12-19: B4 0.15.12 transport and Mac beta gate

### Authenticated transport

The [0.15.12 release](https://github.com/cacheplane/b4run/releases/tag/v0.15.12) ran on a disposable Railway service with Node 24.20.0, a SQLite volume and a short-lived bearer. The ten B4 package integrities matched the release manifest and integration lock. Both startups checked the installed versions and reported deployment lock SHA-256 `05a920de7d5a5a85de057d8cfd68eeff383bdf9635a6bb349f030a7aed8262af`.

The [server probe](https://github.com/cacheplane/b4run/blob/5f02a890744cfb18cc8edefbe0b54c8f3ffd76c3/packages/cli/test/protocol-remote.ts) verified refusal of missing and invalid credentials over HTTPS and before WebSocket upgrade, command receipt identity, ordered replay after reconnect and the stored reply. The [Swift adapter](../../Tests/B4AdapterTests/B4LiveTests.swift) streamed a reply, verified replay and interrupted a second run. It recovered settled `user_stop` with no uncertain effects or pending requests.

The restart command timed out waiting for confirmation. A new process marker and fresh reads confirmed the restart. Both thread generations and run identities survived. A new turn on the stopped thread completed with a matching receipt and fresh run ID. The stopped run remained interrupted. Four model responses succeeded and the lookup ran once across both boots. The temporary resources disappeared from the Railway inventory and the former endpoints returned 404.

### Mac beta gate

The [identity test](../../Tests/CoordinatorTests/AccountManagerTests.swift) failed for both beta identities before [D-330](../decisions/D-330-mac-beta-protocol-execution.md). Nine focused Swift tests then passed, including the [composer check](../../Tests/WorkspaceUITests/NewThreadDraftTests.swift), floor-1 refusal, stale account and credential proofs, permission handling and reconciliation. These tests use simulated accounts. The hosted test hub and signed coordinator require separate verification.
