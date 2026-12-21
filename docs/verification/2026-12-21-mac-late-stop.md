## 2026-12-21: Stop when the reply finishes first

On the signed production Mac before this fix, a 5,720-character reply completed while Stop was still visible. The runtime recorded no control. The composer showed a refresh error even though the next Send succeeded without refreshing.

The focused coordinator fixture reproduced that refusal when the peer had completed the acknowledged turn but the observer had yet to publish it. The original coordinator also cancelled the active run when given an older turn ID. The composer test showed that a terminal reply from Stop left the control on screen.

The Mac now names the displayed turn in its local interrupt request. A late Stop returns the stored outcome for that turn. If completion is visible only on the peer, the coordinator verifies the original submission using the validated snapshot and the remaining Stop deadline. The composer reloads only if it still shows that turn in the same account. A different active turn, missing target or stale generation still fails closed.

The regression cases check completion before and during Stop, zero cancellation requests for completed or mismatched turns, one cancellation on the active path, and a refresh that preserves the draft. The command field is optional for existing callers. Phone execution and the Hub protocol are unchanged.
