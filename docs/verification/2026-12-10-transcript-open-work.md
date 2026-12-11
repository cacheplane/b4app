## 2026-12-10: The transcript and composer draw open work (D-274)

Branch `blove/transcript-open-work`, from `origin/main` c55a31fc.

- `swift build --build-tests`, then the suite in CI's two processes (`B4APP_TEST_POSTGRES_DIR` set): `WorkspaceStorageTests|CoordinatorTests` 621 tests in 89 suites passed; the rest 1927 tests in 201 suites passed (after the review fixes).
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` clean; `Scripts/docs-index.sh --check` passes.
- `xcodebuild build` of `B4App-macOS` and `B4App-iOS` (generic iOS Simulator) succeeded.
- Asserted by tests: a terminal turn with open work draws a running line naming its open agent, with a clock from the turn's start and its messages kept; its open agent and that agent's in-progress children run while its other open steps read Unfinished; the line shows its count and duration at zero; a stored `stopped` agent reads Stopped; an agent left open by an older turn with no open work reads Unfinished; a runtime turn is a group with no message (four cases); the composer's controls are Stop with an active turn, Stop and Send with open work and none, Send otherwise; the palette's Stop is available on the opened thread with open work and sends `turn.interrupt`.
- Not verified: the app on screen with a live background agent (no run of a Claude or Codex agent through the app was made), the phone, and VoiceOver's reading of the new rows. A Codex agent draws as an agent only once PR 252's agent detection is merged.
- Open work is 0 on main today: no adapter writes `payload.agent` or implements `stopOpenWork`, so none of this is drawn until the adapters of pull requests 249 and 252 are on main.
- `DenseTranscriptViewTests` lays out the opened view of an open-work turn (`anOpenWorkTurnLaysOut`).
