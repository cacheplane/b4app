## 2026-12-11: VoiceOver hears requests and turn ends (D-279)

- Red first: with the model's announcement line removed, `theOpenThreadIsHeardOnceAndOthersNotAtAll` timed out waiting for anything to be said; with the dedupe removed, it heard the request and the failure twice each. It passes with both.
- `AnnouncementTests` covers the words: completed, failed, cancelled, never sent and no outcome; a command approval and a question; a resolved request and a running turn say nothing.
- Gates: `swift format lint --strict` clean; `WorkspaceStorageTests` and `CoordinatorTests` 663 passed; everything else 2046 passed on a full rebuild. The first run of the second gate, built over objects from a branch whose `EventKind` had a case in the middle, failed four tests that compare event kinds; that is D-278's stale-build case, and a full rebuild passed them.
