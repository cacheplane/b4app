## 2026-12-15 (the thread row)

- **D-303 A full-size thread row has two lines and an accessories slot (amends D-204, D-208, D-218, D-036, D-298).** This is plan 3 of the background-tasks design (spec `docs/superpowers/specs/2026-12-14-background-tasks-design.md`, "The thread row"; plan `docs/superpowers/plans/2026-12-14-3-two-line-thread-row.md`).
  - **The rule.** A row is full-size when the state the list ranks the thread by is not quiet. `ThreadRowSize.of` is the one place, and background tasks add their two conditions there.
  - **Amends D-204 ("The row").** One line becomes two for full-size rows: the Mac's 44 pt (6 + 16 + 2 + 14 + 6) and the iPhone's 60 pt (9 + 22 + 2 + 18 + 9), with column gaps of 8 and 10. The 28 pt thread row is gone from the Mac's lists (the stowed row and the headings keep 28). The reason line is drawn again, as the status; the spoken label is unchanged without accessories.
  - **Amends D-208, D-218 and D-298.** Size is by state, not by place: a working row is full-size in the lower list and when opened from Collapsed or Hidden, and quiet rows are tiny under "By environment" and in the archived block. A tiny row's mark sits in the 12 pt column. D-298 defined the Mac's quiet rows as tight by where the list draws them (`ThreadListView.tiny`); that function and `RowPlace` are removed, and the Mac's stacks pass `ThreadRow.quietIsTiny`. A tiny row's mark sits in the 12 pt column.
  - **Amends D-036.** `subtle` (`#6F6F73` light, `#86868A` dark) is the status colour: 4.67:1 and 4.99:1 on `surface`. **The accepted exception:** 4.24:1 and 4.49:1 on the selected fill `surfaceRaised`, which `ThemeTests.subtleIsAStepLighterThanMutedAndClearsTextContrastOnSurface` bounds (below 4.5 and at least 4.0 there, and at least 4.5 on `surface`), and 4.40:1 on the Mac's light hover fill, as computed; no test covers the hover fill. `workingGlyph` (`#5F7A10` light) is the list's second lime, for a glyph only.
  - **The accessories.** `ThreadAccessory` values sit on the second line's trailing edge; a larger priority is kept longer, the highest on the trailing edge. Widths are arithmetic on JetBrains Mono's 0.6 em advance, the status keeps at least 40% of the line, and `WorkspaceModel.accessories(for:)` returns none yet. The status truncates before the title, and the spoken label lists accessories after the reason, highest priority first.
  - **Dynamic Type.** The lines are fixed up to the largest ordinary size. At accessibility sizes the title and status wrap, and the accessories take a third line.
  - **Rulings.**
    - The iPhone title stays 17 pt. This agrees with the spec, which already says 17; only the mockup's 16 px differs.
    - A held selected thread keeps its full size. This goes beyond the spec's literal rule and follows D-208's hold.
    - The phone's quiet-row gap between title and mark is now `columnGap` (10 pt, was 8).
    - The iPhone row's content uses `minHeight` at every size and the Mac's is exact below the accessibility sizes, so larger text never clips the row.
    - The `twoLineRows` render is 480 pt tall, because the plan's 420 pt was too small for its rows.
    - Two lines, not a CSS grid: the mockup's grid would shorten the title by the accessories' width, so each line is its own leading/trailing pair sharing both edges, and the title gives way only to the mark.
    - "Working · 3 agents" was the mockup's; the status is `model.reasonLine(for:)`, as it is today.
    - Only the glyph is coloured, not the word: the mockup colours "failed", the spec says the glyph only.
  - **Not checked.** What the gate record lists: `docs/verification/2026-12-15-two-line-thread-row.md`.
