## 2026-12-26: Streaming replies and permission recovery

The 0.1.2 production Mac walkthrough briefly showed a partial reply beside its
completed copy and continued to ask for input after the approval had cleared.
Sampling a separate live 0.15.16 loopback thread showed an open assistant
message with 7, 16 and then 18 characters beside a second, 18-character
checkpoint message. The final activity linked the draft to the checkpoint.

The coordinator keeps the complete private snapshot. During a running turn it
temporarily defers an unclaimed trailing assistant reply when the immediately
preceding open draft belongs to the current run and its bytes match the start
of that reply. A later snapshot decides which IDs remain. Independent activity,
different text, history pages and interrupted replies keep their own identities.

`protocolApprovalResumesWithOneStreamingReply` reproduced both failures on
main at `0f0750da`. It also caught a delayed permission lookup that restored
waiting after receipt acceptance. The test exercises a lost answer receipt,
recovery from an older waiting turn, partial and equal reply text, a separately
identified reply, Stop and settlement. One answer command reaches the peer.
The focused Swift run passed 90 tests across six suites. The separate
`check-coordinator.mjs` integration passed against the locked 0.15.16 packages
with the fixture provider, six provider requests and exactly two tool calls.

This records coordinator and database checks. Physical phone verification
remains deferred.
