## 2026-12-24: Runtime model discovery and phone selection

- The local Codex 0.178.0 app server returned GPT-6.3 Astra, GPT-6.2 Sol, GPT-6.1 Terra and GPT-6 Luna from `model/list`. Discovery created no threads.
- Claude Code 2.1.282 retains the three existing aliases. Unit tests cover unknown and older versions, the 2.1.321 boundary and a later version. The focused adapter, runtime option, draft, palette, event and session selection passed 138 tests in 11 suites.
- On the iPhone 17 Pro simulator with iOS 26.5, `Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/GlassComposerTests/testModelPickerSwitchesBetweenMirroredRuntimes` passed. The harness supplies two mirrored connections. It selects Fable, reopens the menu, checks the selection, then repeats with GPT-6.3 Astra.
- This checks the picker with fixture data. It does not send a turn, establish provider entitlement, exercise a physical phone or change the installed apps.
