## 2026-12-15 (starting a turn on a busy B4 thread)

- **D-299 Check the Thread before a fresh start (amends D-290).** Another client can own a turn even when the Mac has no active local turn. A b4run loopback check at the source tree of `1bc3f4f5a` replayed an exact retry but refused a fresh messages-array start with `invalid_argument`. The active path expects an injection message. No second Run or injection was recorded. This was a server fixture with app-shaped requests.
  - For a new staged B4 start, check the current Thread and generation before storing a local turn. Refuse an active turn or permission wait. Leave the draft in place. Steering remains an explicit action subject to D-293.
  - A read cannot reserve the Thread. If a first send races and returns a matching, receiptless argument or busy refusal, mark that attempt unsent and keep its text. A lost response or a refusal during replay cannot rule out earlier acceptance. Keep the existing lookup and reconciliation path for those cases.
  - The check leaves generic peers, the production gate and candidate pins unchanged. Live acceptance remains open under A10.
