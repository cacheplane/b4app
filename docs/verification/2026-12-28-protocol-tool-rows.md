## 2026-12-28: Agent Protocol tool rows and folderless thread creation

Two regressions from the phone walkthrough reproduced locally. The Mac stored
a tool result as unsupported content, so the phone received an `unknown` row.
The CLI sent the current directory to an Agent Protocol thread unless the
caller passed `--no-folder`. The coordinator refused that request.

- `ThreadNewCommandTests` covers default, explicit and omitted directories on
  both server connection kinds. Local folder selection and conflicting flags
  keep their previous behavior.
- `protocolToolRecoveryMirrorsOnlyNameAndOutcome` recovers the same message
  with a missing name and then a known one. It checks one stable row, a
  denied step inside a successful message, private output exclusion and
  rollback if the name echoes a permission grant.
- `DenseTranscriptTests` checks that a cached tool placeholder reads “Tool”
  until refreshed and that a named refusal draws a declined step.
- The local coordinator check uses the published 0.15.18 server and a
  simulated model. It checks the stored name and status for both permission
  decisions and counts actual tool executions. The Node suite separately
  exercises streaming, interruption, restart and fixture cleanup.

Signed Mac and paired phone verification remain open. Use a new synthetic
thread with the same pairing and verify the recovered row after sync.
