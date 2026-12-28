## 2026-12-27: The Mac thread's field

The gate for D-391, the second stage of the Mac thread's redesign. **The focused suites and the pictures are done. No menu in the field has been opened with a real mouse, no turn was run with a real provider, and the smoke journeys were changed but not run on this Mac.**

| Check | Result |
|---|---|
| The field's suites: `FieldFitTests`, `FieldButtonTests`, `StopHoldTests`, `NextTurnTests`, `FieldPickersTests`, `SentWithTests`, `RuntimeOptionsTests`, with the composer's (`ComposerRowPlacementTests`, `ComposerChoicesRowTests`, `ComposerTurnNoteTests`, `ComposerControlsTests`, `ComposerTextViewTests`) and `GlyphTests` | 101 tests. The first run failed three `FieldPickersTests` on expectations that did not allow for the button's 44 pt target, a note above the field, and the narrow text beside "Bypass permissions"; corrected, all 10 of that suite pass |
| `B4APP_SNAPSHOT_DIR=<dir> ./Scripts/test-swift.sh --filter threadField` | Passed; every state looked at in the widest and the narrowest column |

- At 480 pt the permission is its shield and the model keeps its name; "Bypass permissions" keeps its words in ink, with the least room for the text (145 pt).
- `FieldPickersTests` follows the pickers' places as a draft is typed and as a turn starts: they do not move.
- The button is pressed within a second of taking Send's place, and nothing is sent; after it, Stop goes to the coordinator once.
- `SentWithTests` reads the record after the runtime's echo, a failed send, a steer and a coordinator restart.
- `ComposerMenusSmokeTests` reads the thread's two menus in the field; `B4RuntimeSmokeTests` waits for Stop to take a press. The iPhone's and iPad's files and tests are untouched.
