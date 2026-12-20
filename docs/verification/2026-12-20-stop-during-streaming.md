## 2026-12-20: Stop during a long Agent Protocol stream

### Reproduction

On the signed Mac beta with 0.15.13, Stop on turn nine showed `protocol_invalid`. The run completed with 2,513 message events. The runtime received no control. A follow-up message worked on the same thread.

An isolated Swift coordinator and the published server reproduced the refusal with eight completed replies followed by a burst of synthetic model deltas. The observer already identified the acknowledged running turn. Stop's additional thread read timed out after 15 seconds, before any cancellation request.

A second loopback trace with that read removed showed why the response matters too. Under load the exact cancellation took 20.3 seconds to return HTTP 204. The trace kept the upstream request open after the client timed out. SQLite recorded one applied control and `user_stop`.

### What Stop checks

Use the live observer only when its projection revision still matches storage and its running segment belongs to the active acknowledged turn. Otherwise read one current snapshot. Check thread, generation, maintenance, turn and current run before sending. A continuation can have a different run ID from the root. Keep the account and credential checks at dispatch.

Allow the control request the remainder of 25 seconds from entry, within the Mac's 30-second request. A failed response leaves cancellation unconfirmed. A successful request leaves the outcome open until reconciliation. Never retry a lost cancellation during recovery.

### Local checks

The coordinator regression failed against the previous implementation. It covers an unacknowledged turn, a failed snapshot read, a stale generation, a missing run, and a running image with the snapshot endpoint unavailable. The last case requires one exact cancellation, no new thread read, and normal completion if the peer finishes first.

Two isolated nine-turn checks on 0.15.13 confirmed one applied control and `user_stop` each. One streamed 16 deltas every 230 ms and received Stop six seconds into the last reply. The other delayed the HTTP 204 for 17 seconds so the terminal event arrived first. The reply did not move the turn back to stopping.

A heavier burst of 60 deltas every 230 ms finished before the server processed the control. The probe expected cancellation and failed. SQLite recorded `not_applied` and `completed`. The app reported completion. This change removes the unnecessary read and preserves the outcome. It does not guarantee server responsiveness under saturation.

Production and phone execution stay gated.
