## 2026-12-10: A send that never ran says Not sent (D-270)

- **Found.** 2026-11-20 smoke test: a send to a Codex thread another process held was refused ("This Codex thread is open in another app … Nothing was sent."); the thread drew the message with a red "Turn failed." under it, and after the resend the message stood twice. Its turn row: `terminal`, `failed`, submission `prepared`, no native id.
- **Red.** `aTurnThatWasNeverSentSaysNotSent`: "Turn failed." and drawn as a failure (2 issues).
- **Green.** The transcript suites (`DenseTranscriptTests`, `DenseTranscriptViewTests`, `TranscriptCorpusTests`, `TranscriptScrollTests`) pass, 120 tests.
- **Gates.** `swift test` in CI's two processes: 616 tests in 88 suites (`WorkspaceStorageTests`, `CoordinatorTests`) and 1912 tests in 201 suites, all passed. `swift format lint --strict` and `Scripts/docs-index.sh --check` clean.
- **On screen.** A Local build of this branch, the same Codex test thread: the refused message reads "Not sent." in muted text; the resent copy below it has its reply.
- **Not checked.** The phone; VoiceOver's reading of the note.
