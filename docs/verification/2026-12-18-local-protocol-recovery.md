## 2026-12-18: Local Mac permissions and recovery after Stop

The [local Mac execution gate](../decisions/D-325-local-protocol-execution.md) stays in place. This check used an isolated account, a loopback hub, a signed local coordinator and a SwiftUI test host that drove the workspace model. The provider responses were scripted.

- A proposal offering **Allow Always** reached the generic adapter scope check and failed. The coordinator now checks the protocol's advertised decisions. A mixed batch rejected a persistent grant on the ineligible proposal and sent the eligible grant with the other proposal's denial.
- With published B4 0.15.11, the app recovered the interrupted turn, but the server refused the next message on that thread with `not_supported`. Continuing that conversation requires the companion B4 CLI fix for stopped built-in agents. The Mac change alone does not resolve it.
- With both local changes, the workspace displayed a partial reply and the final text. Stop interrupted a held tool. Allow Once, Deny and Allow Always produced the expected outcomes. A repeat proposal used the remembered grant. After restarting both the coordinator and the server, a fresh client recovered the completed and interrupted turns, then sent a third turn to the same thread and received its reply.
- The provider recorded eleven requests. The tool log contained one held lookup and three authorized calls. The denied call never ran, and the stopped tool never repeated. Hub sync drained before sign-out.

This exercise did not use a physical device, a distributed build or a live model for the post-Stop follow-up. Beta and production execution remain disabled.
