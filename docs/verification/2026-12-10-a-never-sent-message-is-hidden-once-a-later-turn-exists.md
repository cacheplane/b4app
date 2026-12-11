## 2026-12-10: A never-sent message is hidden once a later turn exists (D-275)

- Red first: `aNeverSentTurnIsHiddenOnceALaterTurnExists` drew `u1, note-t1, u2, a2` before the change; `aTurnTheRuntimeFinishedIsNotLeftUnsent` stored the finished turn as `prepared`. Both pass after it. The two guard tests (`aNeverSentTurnThatIsLatestKeepsItsMessageAndNote`, `aFailedTurnThatWasSentStaysWhenALaterTurnExists`) passed before and after.
- `TranscriptCorpusTests.aFailureKeepsItsSuccessfulPrefixAndTheRetryIsItsOwnInvocation` failed with the rule while its helper built turns with `Turn`'s default `prepared`; it passes with the helper marking them `acknowledged`.
- Gates: `swift format lint --strict` clean; `WorkspaceStorageTests` and `CoordinatorTests` 633 passed, everything else 1958 passed; `docs-index.sh --check` passes.
- On screen (Local build of this branch): the "Smoke: Codex" thread, whose never-sent "Reply with the word hello." was followed by a resend, now shows the message once, answered "hello"; before, it showed it twice with "Not sent." under the first.
