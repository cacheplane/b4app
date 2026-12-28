## 2026-12-27: The working card and the line, behind the switch

The gate for D-393, the fourth stage of the Mac thread's redesign. **Fixture-tested and looked at in pictures. It has not been used by hand with a real runtime, and nothing moves smoothly yet: motion is a later stage.**

| Check | Result |
|---|---|
| `WorkCardTests`, `TurnLineTests`: every row of the design's tables that this stage has, without views | pass |
| `DenseTranscriptTests`, `TranscriptCorpusTests`: the form the iPhone draws | pass; the new rows were named in their three switches and no expectation changed |
| `ThreadCardViewTests`: the card over the field, a step opening, the line opening in four sizes of window, half the room, the switch off | pass |
| 14 states in light and dark at 480 and 720 pt (`B4APP_SNAPSHOT_DIR`, `ThreadCardViewTests/captures`) | drawn; a selection looked at |
| Every test of `WorkspaceUITests` | 2,010 tests in 161 suites: all pass but `GlyphTests.noSymbolIsNamedOutsideGlyph`, which met the payload key "command" in `WorkCard.swift`; the key joined its list and it passes |

- The phone's form came back empty at first, because the new form's test for a group used it up; those unedited tests caught it.
