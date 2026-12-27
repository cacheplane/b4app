## 2026-12-26: One hardware Return, one pick

Checked on a Mac running macOS 26.5, on 2026-12-26, against the fixture app on an iPhone 17 Pro Simulator with iOS 26.5. The decision is D-371. No iPhone, iPad, physical keyboard, live provider or hub was involved. Other work shared the Mac, at a load average between 60 and 430 on 10 cores.

### The fault, with both handlers logged

| Key | What reached the field |
| --- | --- |
| XCTest `typeKey("\n")`, at the standard and the largest text size | a key press, then a submit about 0.1 s later; both picked |
| The Simulator's own Return key | the same two, 0.03 to 0.06 s apart; both picked |
| XCTest `typeKey(.return)`, `typeKey(.enter)`; the on-screen Return (`typeText("\n")`) | neither |

After "/tool1", a command that takes more words, the submit found the list closed and called the composer's `onReturn` with "/tool1 ". The harness's composer sent nothing, so no message was seen to go out.

### With the change

| Command | Result |
| --- | --- |
| `GlassComposerTests/testOneHardwareReturnPicksOnce`, `-test-iterations 3` | 3 of 3 passed |
| The same test with the old key handling put back | failed on both screens: "the values", "and they stay" |
| `GlassComposerTests`, whole | 12 of 13 passed; the new test failed, below |
| `./Scripts/test-swift.sh --filter WorkspaceUITests` | 1820 tests passed |
| The Simulator's own Return key | one submit, one pick, the values open |
| `swift format lint --strict` on the changed files, `Scripts/docs-index.sh --check` | clean, passed |

- **The new test's failure.** In a thread the list was right, but the field had no focus for the text the test typed next. The Simulator's log shows iOS holding the main thread for 13 s over the key, first in `GSKeyboardHWKeyboardLayoutsForName` reading its keyboard layout file, the keyboard service dropping the app after 5 s ("timed out with 1 assertions remaining, disconnecting"), then the field taking the focus back (D-220) and losing it again 0.3 s later. What took it the second time is not known.
- **Tried, and not repeated.** 67 Returns in a thread, some on an empty draft and some picking "/model", with stalls of up to 1.5 s put before, during and after the field's end of editing: the focus came back every time. The test now taps the field before it types again, so it does not check the focus.
- **Not checked.** A physical keyboard, an iPad, an input method's Return, Shift-Return, and Escape, which XCTest's key never delivered to the app.
