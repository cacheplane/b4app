## 2026-12-29: Declining an Agent Protocol approval from the CLI

### Original locked-phone check

On the signed 0.1.5 Mac candidate from ac6a6c0a, the paired iPhone showed
an approval while locked with Mirroring disconnected. The server used
0.15.18 on loopback with a simulated provider. The CLI sent `decline: true`.
The coordinator refused it before and after thread reconciliation.

Stopping the turn cancelled it, cleared the request and ran no guarded tool.
The Hub logged Apple acceptance for the alert at 16:40:50 UTC and withdrawal
at 16:49:57 UTC for the same request key at both destinations. The owner
confirmed the alert disappeared from the locked phone. This verified
withdrawal after Stop. Explicit denial needs a separate device check.

### Regression checks

Before the fix, the CLI accepted each of the three conflicting combinations
of `--decline` with another response. In the two-approval coordinator test,
the existing phone decision worked and the CLI decline failed with
`protocol_invalid`, matching the device session.

After the fix, two local runs passed 75 tests in 13 suites. The CLI test
checks the exact request parameters, rejects mixed responses and preserves
repeated answers. The coordinator peer checks one complete `input.respond`
batch containing `always` and `deny` for both the CLI and phone paths.
Empty and conflicting replies leave the proposals unanswered. The tests
also cover dismissal of a question, a lost receipt and restart.

The separate loopback coordinator check passed against the published
0.15.18 packages with a simulated provider. It exercises direct approval
decisions, streaming, Stop, reopen and replay. The signed CLI and phone
still need the explicit denial walkthrough.
