## 2026-12-26 (one rule for icons)

- **D-385 Every icon the app draws takes its size and weight from a role and its colour from one rule, and one meaning has one symbol on the Mac and the iPhone; tests hold the names, sizes and weights, and nothing holds the colour (refines D-036; keeps D-221, D-307, D-356 and D-365).** The owner asked for the app's icons to be aligned: "some drift, some misalignments, and some inconsistencies". Of three directions the owner chose to keep Apple's symbols and give every icon one of a few roles. The design is `docs/superpowers/specs/2026-12-19-icon-system-design.md`; the plan is `docs/superpowers/plans/2026-12-20-symbol-roles-and-vocabulary.md`. The app's own status marks and step glyphs are D-339's and are not under this rule.
  - **Names.** `Glyph` (`Sources/WorkspaceUI/Theme/Glyph.swift`) has one case for each thing an icon means and is the only place that writes a symbol's name.
  - **Roles.** `GlyphRole` fixes size and weight and `GlyphImage` draws a glyph in one (`Theme/GlyphRole.swift`). In points, Mac / iPhone. On the iPhone `control`, `inline`, `indicator` and `accessory` grow with the text; the others take the size their container gives them, and a cap does not grow:

    | Role | Size | Weight | For |
    |---|---|---|---|
    | `control` | 14 / 18 | regular | A button that is only an icon |
    | `controlOnFill` | the button's own | semibold | A glyph on a filled disc or on glass: Send, Stop, the glass ＋ |
    | `inline` | the label's | the label's | An icon beside a label, centred in an 18 pt column |
    | `indicator` | 10 / 13 | semibold | A chevron or a tick |
    | `keyCap` | 10.5 | medium | A key's cap (D-221) |
    | `accessory` | 9 / 10 | regular | A thread row's task marker (D-307) |
    | `fitted` | a fraction of its container | regular | The avatar's person, a task tile's Stop, the Agent Protocol mark, a small menu's icon |

  - **Colour.** This is the call site's to follow: `GlyphRole` sets no colour, and no test checks it. A control is muted; it is ink when it is its surface's main action or reports a state that is on. An icon beside an ink label is muted, so the label leads. Danger is for delete and failure, and an icon beside a label in the accent or in danger takes that colour. New thread's plus in the Mac's sidebar stays ink, as that surface's main action.
  - **What the system draws** (menus, the iPhone's bar items, swipe actions, a tab's menu) takes the symbol alone, with no size or weight.
  - **One symbol per meaning.** What changed:

    | Meaning | Symbol | Was |
    |---|---|---|
    | View options, the iPhone's bar item | `line.3.horizontal.decrease` | the same in a hollow circle; filtered, it is still the filled one |
    | Edit Environment, the iPhone's menu | `slider.horizontal.3` | `pencil`, which now only means Rename |
    | Stop turn, in the palette | `stop.fill` | `stop` |
    | Mark as unread, in the palette and the `/` list | `circle.fill` | `circle`, which is now only a radio's empty circle |
    | Close tab | `xmark` | `xmark.square` |
    | GitHub, in the profile menu | `arrow.up.forward.square`, which turns round for right-to-left | `arrow.up.right.square` |
    | Add a known folder, on the iPhone | `plus` | `plus.circle` |
    | Open, in a tab's menu | `arrow.right`, as Open thread has | `arrow.up.forward.square`, which now only means leaving the app |

  - **An environment's row in the palette keeps the folder.** Its command is "New thread here", but the row is titled by the environment and says "Environment", so its icon names the place, as a folder does everywhere else. With the pencil nothing but the small word said what the row was.
  - **New thread has two drawings, on purpose.** It is a plus on the Mac's sidebar button, which the owner chose with that button (D-365), and the pencil everywhere else.
  - **Exceptions to the roles.** These are all of them; a new one needs a decision. `GlyphTests` lists each with its reason.
    - `ChoiceLabel`'s 8 pt arrow under the composer, since the line's widths were fitted to it (D-356).
    - New thread's plus in the Mac's sidebar: it starts exactly over the tiles' marks (D-365), and in the 18 pt column it started 2.5 pt right of them.
    - The import sheet's two bordered buttons, Refresh sessions and Edit thread name: they are as tall as their symbol, and 14 pt made them taller.
    - Copy URL on a task's tile, where the 18 pt column shrank the address.
    - The iPhone's Background bar item, which the system sizes.
    - Send, in the two places that draw it with no button: `ComposerCircleStyle` sizes it, with the role's weight.
  - **How it is held.** `GlyphTests.noSymbolIsNamedOutsideGlyph` fails on any string in `Sources/WorkspaceUI` or `Apps` that is a symbol's name, apart from a short list of words that are not icons. `noSymbolIsDrawnOutsideARole` counts every `Image(systemName:)` against the exceptions above, and every label, button or menu given a symbol's name (`systemImage:`) against a table of what the system draws and of the composer's buttons, which `ComposerCircleStyle` sizes. It counts by file, so one site swapped for another in the same file is not seen, nor is a name put together from parts or passed through a variable. `theVocabularyIsTheSpecs` pins the 25 names this decision speaks of, and the Settings pages'; the other names are only in `Glyph`.
  - **On iOS** a Debug build of the app checks at launch that every symbol exists. The layout harness does it on the `choices-fit` screen only: a lookup at every launch would make the symbols ready before a first long press, and hide the stall D-324 traces there. A Debug run of the app does look them up at launch, so that stall cannot be looked for in one.
  - **Calls the owner has not made.**
    - An icon beside an ink label is muted (the owner was asked and did not answer) and takes the label's weight.
    - Lead columns are 18 pt everywhere; the palette's and pickers' were 16.
    - Send and Stop are semibold; they were bold.
    - The iPhone's 18 and 13 pt. A heading's chevron there was 9 and is visibly larger.
    - At the largest text the iPhone's palette and `/` list cut a long title one or two letters sooner, since the column grows with the words.
    - The system's spinner stays for the app's short waits.
  - **Not proven.** No real iPhone, no iPad, no right-to-left language, and neither app opened by hand. In dark the iPhone's system now and then draws the bar's Back button square; in 28 launches a side it did so 6 times on main and 2 here, and why is not known. The gate is `docs/verification/2026-12-26-one-rule-for-icons.md`.
