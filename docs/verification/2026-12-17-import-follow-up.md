## 2026-12-17: Live verification of the session import fixes

All three [earlier findings](2026-12-17-packaged-live-session-import.md) passed on `ec19dc954f9f858db64ac63085b5e5a88e64296d` (D-319), built from `51b6c9b5` with the follow-up changes.

### Regression checks

- The five focused tests failed before the fixes and passed afterward. They cover a hosted multiline Codex bubble, the quiet row reason, the changing phone mirror, a delayed Claude preview through the sheet, and coordinator previews and ownership for both providers. The coordinator fixture adds 2.2 seconds to each Claude account probe. The sheet fixture holds its reply for 4.4 seconds.
- The broader run passed 343 tests in 18 suites, including the hosted Recents and Projects journeys. Strict Swift format lint passed across Sources, Tests, Apps and Package.swift.

```sh
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter 'ActivityQueryTests|AttentionModelTests|MirrorActivityTests|MirrorStoreTests|DenseTranscript(View)?Tests|SessionBrowserTests|ThreadImportTests|SessionDiscoveryTests|SessionPreviewTests|ImportJourneyTests|PreviewTextTests|AttentionTests'
B4APP_FLAVOR=local B4APP_SIGN_IDENTITY=- B4APP_SKIP_NOTARIZE=1 ./Scripts/package.sh
codesign --verify --deep --strict -v 'dist/Agent Workspace (Local).app'
```

### Packaged live run

macOS 26.5, Xcode 26.6, ad hoc local Release 0.1.0. Strict verification passed. ZIP SHA-256 `3922353db8ed8848a1b9dac33831d43975308d818a26ac0411a0abf9fe6d6fa4`. Used the packaged app, bundled coordinator and PostgreSQL, private runtime and data directories, a seeded local account and signed-in provider CLIs.

| Check | Codex CLI 0.178.0 | Claude Code 2.1.282 |
| --- | --- | --- |
| Fresh external session in its own folder | Distinct random word, replied ready | Distinct random word, replied ready |
| Packaged coordinator previews with zero workspace threads | Exact exchange in 1.07 s | Three exact exchanges in 0.41, 0.39 and 0.42 s |
| First sheet preview and inline confirmation | Recents, both messages | Projects, both messages |
| Imported history before sending | Full prompt visible on screen and accessible, sidebar “Read” | Full prompt accessible, sidebar “Read” |
| First app and coordinator restart | Same owner, folder and IDs, two messages and zero local turns | Same owner, folder and IDs, two messages and zero local turns |
| Blind recall through the Mac composer | Exact word | Exact word |
| Second restart and reconciliation | Four messages, one completed local turn | Four messages, one completed local turn |

Both restarts changed the app and coordinator process IDs and coordinator epoch. The first preserved both sidebar labels. Each composer sent “What word did I ask you to remember? Reply with that word only. Do not use tools.” The second restart preserved the app, provider and local turn IDs and both complete transcripts on screen. A separate empty workspace then rediscovered both native sessions and returned their exact latest exchanges without adopting either.

Stopped the isolated processes, archived the new Codex session and left the Claude session in native history. Live preview timings were faster than the earlier loaded run. The delayed fixtures exercise the previous timeout boundary. The mirror check used fixtures. This run excluded hub sign-in, paired devices, production signing and notarization.
