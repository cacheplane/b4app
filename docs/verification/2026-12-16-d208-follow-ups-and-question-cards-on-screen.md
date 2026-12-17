## 2026-12-16: D-208's follow-ups and the question cards, on screen

The D-208 follow-ups closed in #326 (the view settings shown before the threads on connect, tiny rows' 8 pt marks) and the runtime-request cards (Claude Code's `AskUserQuestion`, a Codex file-change approval approved and declined, live-tested through the adapters in #334) had never been looked at in the running Mac app. This record is what was seen in a Debug build of main at 9aba464e, driven with background computer use, on 2026-12-16 between 20:55 and 21:35 UTC. Codex 0.166.0 (`gpt-6.2-sol`) and Claude Code 2.1.282 (the account's default model), on the owner's logins. B4 was not run. No code changed and no decision was needed.

### How the app ran beside the installed ones

The installed Local, Beta and prod apps kept running, and none of their data was opened.

- **The app.** `xcodebuild build -scheme B4App-macOS -destination 'platform=macOS'` (Debug, local flavour) with `-derivedDataPath` in a scratch folder and two command-line overrides: `PRODUCT_BUNDLE_IDENTIFIER=com.cacheplane.b4app.local.gate` and `B4APP_URL_SCHEME=b4app-gate`. The other bundle id keeps its `UserDefaults` domain and Launch Services identity apart from the installed `com.cacheplane.b4app.local`, and the other scheme keeps sign-in callbacks away from it. A Debug build carries no LaunchAgent (`LaunchAgent.isBundled` is false), so it registers none. Its `Info.plist` still says `B4AppFlavor` `local`. It was launched from the build folder, not installed, by running `Contents/MacOS/Agent Workspace` under `env -i HOME PATH USER TMPDIR` plus `B4APP_RUNTIME_DIR` (`$TMPDIR/b4gui`) and `B4APP_DATA_DIR` (a scratch folder).
- **The hub.** This tree's `Hub/` (`cargo build --locked -p b4hub`), on its own PostgreSQL cluster (`.build/postgres`, `initdb` into a scratch folder, port 55931). `b4hub migrate` applied 25, then `seed --org gateui --user gateui` and `enroll`; `serve --bind 127.0.0.1:8080` with `B4HUB_SIGNUP=open`, `B4HUB_WEBAUTHN_RP_ID=local.b4.run`, `B4HUB_PUSH_SENDER=spool`, and a generated app password and secret key. `/readyz` read `"migrations":"current"`, `"supportedClientProtocol":2`. No Docker and no `Hub/.env`.
- **The coordinator.** `.build/debug/b4app-coordinator`, started by `agent-workspace doctor` under the same environment. `agent-workspace hub join http://localhost:8080` took the enrollment code on stdin; `hub status` read `account gateui@gateui`, `relay connected`. No passkey, no sign-in sheet. The app found this coordinator on its socket and showed "Gate UI · Coordinator connected".
- **The threads.** `connection add --kind claude` and `--kind codex`, then three Claude threads in one folder (`alpha`) and two Codex threads in another (`beta`), with no turns, so all five were quiet.
- **Afterwards** the app was quit, `hub leave` revoked the device and removed its token, and the coordinator, hub and cluster were stopped and their scratch data deleted. The app locks were released.

The view settings were changed by `viewSettings.set` on the coordinator's socket, not from the View options menu: background control cannot open a pop-up menu. That is the setting under test (the stored one), and the app learns it the way it learns one from another device.

### What was seen

| Check | Expected | Seen |
| --- | --- | --- |
| The list on connect, "By environment" stored | the list draws grouped from its first frame | Passed, as far as a screenshot can tell. The app was quit, the arrangement set to `byEnvironment`, and the app relaunched; the first capture, about 1.5 s after launch, showed "alpha" (3 rows) and "beta" (2 rows). No capture showed the flat list. |
| The list on connect, Collapsed stored | the quiet rows stowed from the first frame | Passed, as above: the first capture after a relaunch with `quietThreads` `collapsed` showed only "5 more". |
| A change while the app is open | the list follows at once | Passed: setting `needsYouFirst` and `shown` from the socket brought back the five flat rows within a second. |
| Quiet rows on the Mac | tiny rows; an 8 pt mark box | The rows are tiny: 20 pt rows in the small face, beside 44 pt two-line rows for the threads that replied. No mark is visible on them, which is the design: a tiny row on the Mac is always a quiet one (`ThreadRowSize.of`), and the quiet mark draws nothing in its box (`ThreadMark`). The 8 pt size is therefore not visible on the Mac; see "Not checked". |
| Claude Code `AskUserQuestion` | the question card; the answer reaches the runtime | Passed. The live test's prompt was sent from the composer. Within 3 s the thread read "Waiting for you", the row went full-size with "Has a question for you", and the card read "The agent has a question", "AskUserQuestion", the header "Colour", "Which colour do you prefer?", a chooser (Choose…, Red, Blue) and "Submit answers", disabled until a choice. Blue, then Submit answers: the card went, the turn completed with the answer "Blue", and the row read "Replied just now". |
| Codex file-change approval, approved | the approval card; Allow once writes the file | Passed. The thread's model and permission were set to `gpt-6.2-sol` and "Read only" with `thread.update` on the socket (the composer's summary line is not clickable in the background); the composer then read "Codex · GPT-6.2-Sol · Read only". The live test's prompt for `approved.txt`: the card read "The agent wants to change files" with Allow once, Allow for session and Deny, and the row "Waiting for your approval". Allow once: the turn completed with "done" in 21 s, and `approved.txt` holds `ok`. |
| Codex file-change approval, declined | Deny leaves no file | Passed. The same prompt for `declined.txt`, the same card; Deny: the activity line read "1 message · 1 step, 1 declined · 19s", Codex answered "The patch approval was declined. `declined.txt` was not created.", and no `declined.txt` exists. |

Screenshots of each row are kept outside the repository, in this session group's shared notes folder (`onscreen-d208-questions-evidence/`), since gate records carry no images.

### Not checked

- **The first frame itself.** A background `app_screenshot` cannot be taken before the window draws and the connect finishes, so the earliest capture is about 1.5 s after launch. That the list waits for the settings is pinned by `ViewSettingsModelTests.theThreadsWaitForTheSettingsOnConnect`; on screen, no capture in three launches showed the wrong arrangement.
- **A visible 8 pt mark.** On the Mac only quiet rows are tiny, and quiet draws no mark, so there is nothing 8 pt to see. The 8 pt size is drawn visibly only by the iPhone's tab strip (`ThreadTabStrip`, `tiny: true`), which this gate did not run. `ThreadListTests.tinyRowsDrawEightPointMarks` measures the drawn mark in every state.
- **The View options menu and the composer's pickers by hand.** Background control does not open pop-up menus, so the settings and the Codex thread's model and permission went over the socket.
- **Allow for session**, and a Codex question card: Codex 0.166.0 offers its question tool only in Plan mode, which an app thread never sets (`docs/verification/2026-12-16-runtime-requests-and-a-codex-no-folder-start-live.md`).
- **The phone's cards**, and the installed Local app: it was neither launched nor touched.
- **The test suites.** This change is documentation only; `swift format lint --strict` and `Scripts/docs-index.sh --check` were run.
