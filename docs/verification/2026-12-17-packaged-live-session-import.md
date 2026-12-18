## 2026-12-17: Packaged Mac import and live continuation on main

**Continuity passed for both providers. Three product issues remain.** Tested `d05416acd1fb3e8a6aaf14176a6b82d199a13f8d`, still the tip of origin/main at the end of the run. See the [previous packaged keyboard and VoiceOver pass](2026-12-16-packaged-session-import.md).

### Build and scope

- macOS 26.5, Xcode 26.6, local Release 0.1.0. Built with `B4APP_FLAVOR=local B4APP_SIGN_IDENTITY=- B4APP_SKIP_NOTARIZE=1 ./Scripts/package.sh`. Strict deep code signature verification passed. ZIP SHA-256 `5673c61c429f81453e3f57afa72a5e8eb1a45c85d78b78c9b3784107338f4040`.
- Used the packaged app, bundled coordinator and PostgreSQL with a seeded local account and private data and runtime directories. Used live signed-in Codex CLI 0.178.0 and Claude Code 2.1.282. This pass excluded production signing, notarization, hub sign-in and paired-device sync.

### Procedure and evidence

1. Started one fresh external session per provider in a separate empty folder. Asked each to remember a distinct random word and respond only with `ready`. Both replied and exited. Compared the native IDs returned by the CLIs throughout the run.
2. The packaged coordinator discovered one candidate per test session in the expected directory. Both previews returned the exact prompt and reply with no change to the empty thread list. Claude needed a retry.
3. In Import Session, searched Recents for the Codex folder and Projects for the Claude folder. Codex showed both messages. Claude showed the unavailable fallback even after refresh. Reviewed the provider, folder and time, then confirmed each import in the app. Both records had the original native ID, correct folder, available continuity, two exact messages and zero new turns.
4. Stopped and relaunched the app and coordinator. Confirmed new process IDs and coordinator epoch. Each session resolved to its original app owner. Sent the same question from each composer without supplying the word, “What word did I ask you to remember? Reply with that word only. Do not use tools.” Both returned their own exact word.
5. Reconciled both threads, restarted both processes again and repeated the identity, ownership and transcript checks. Exactly two workspace threads remained. Each had the same app and native IDs, four ordered messages and one completed local turn with the same turn ID across restart.
6. After stopping the first workspace, opened a separate empty account and database. Rediscovered both native sessions as candidates. The coordinator returned both exact latest exchanges. The packaged UI also showed both updated previews, including Claude inline review. The second workspace still had zero threads at shutdown. Archived the new Codex test session after shutdown. Left the Claude test session in native history.

### Findings on main

The [follow-up verification](2026-12-17-import-follow-up.md) covers the fixes for all three findings.

- **Blank imported Codex user bubble.** The preview showed the prompt. The transcript omitted it from the accessibility tree and rendered an empty bubble. The stored user item had 85 characters in `payload.content[0].text` and no top-level text. The user branch in `Sources/WorkspaceUI/TranscriptView.swift` reads only `payload["text"]`. Cover native content blocks and existing imported rows in the rendering fix. Verify both the visible and accessible text before and after restart.
- **Intermittent Claude preview.** Five consecutive read-only requests returned unavailable in 3.06–3.25 seconds under load. Four separate successful auth status probes took 2.81–3.59 seconds each. `ClaudeSessionPreview.swift` verifies scope before and after the read within a shared three-second budget. These timings suggest deadline exhaustion. Test slow probes, preserve both account checks and align the coordinator budget with the UI timeout. Confirm that retry works without switching workspaces.
- **Incorrect sidebar accessibility label.** Both imported threads exposed “No messages yet” through restart until the first local turn completed. `WorkspaceModel.reasonLine(for:)` uses a missing latest turn ID to infer an empty conversation. Distinguish imported history from an empty thread without creating synthetic turns.
