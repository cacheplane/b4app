## 2026-12-26: What stands over the iPhone's message field in a small room

Checked on a Mac running macOS 26.5, against the layout harness on one Simulator, an iPhone 17 Pro on iOS 26.5. No iPhone, live provider or hub was involved, and neither app was launched. A 667 pt phone is an estimate: `LAYOUT_SHORTER=82` and `LAYOUT_WIDTH=375` (D-363). The room of a phone on its side is one too, `LAYOUT_SHORTER=283`; it was also looked at once on its side, by a temporary change to the harness that is not committed.

This record is for efe99d12, with main merged up to 50f5b638. It replaces the ones written for the earlier versions. Rows that name an earlier commit were run on that one.

**Correction.** The checks "the field is over the keyboard" behind those two records were 44 pt too lax: the keyboard's own frame leaves out the bar of suggestions over its keys. They passed with a field partly covered. Every check now takes the top of that bar.

### Before

Main at c0a19875:

- At the largest text size, with a pick from the `/` list that fails, the bar over the keyboard was offered 257 pt and took 317. The notice was offered 155 of it and could not be shorter than 215. The field went partly under the keyboard.
- On a new thread whose Mac is offline, the notice went under the navigation bar and the last choice under the keyboard.

The first version (a9547612) let the notice alone scroll. Seen failing on it:

- **A running turn, largest size:** the field was under the keyboard before there was any error.
- **A pending approval, default size, keyboard up:** the notice was given no height. No error was seen at all.
- **The headline, medium accessibility size, a phone with room:** it went away though it fitted.
- **A refused start, largest size:** the reason was one cut line, half under the keyboard.

The second version gave each part a least height. Seen failing on it (c4a533e2):

- **Two approvals in a small room:** touches on one point answered the first and then the second, `git push --force origin main`, whose command had not been drawn. **The Mac had this fault too**, shown in a hosted window: without the hold the second one's buttons were live at once, and without the scroll its heading was 268 pt out of view.
- **The least heights added up past the room**, and the field went under the keyboard, whose top was at 539: Send ended at 559 with an approval alone at the largest size, at 545 with a Codex question and an error at the default size, and at 567 in the room of a phone on its side.
- **Details opened from the room's bottom edge:** what they show was out of view.

The third version read only the first request (dbf1fe62). Seen failing on it, with three approvals and the second answered: on the Simulator, touches on the same point answered the third, `rm -rf ~/Documents/reports`; in the Mac's hosted window the third one's heading was 566 pt out of view.

The fourth version read a request that took another's place, and nothing when requests only went from the end (fb345361). Seen failing on it, with three approvals and the third answered: on the Simulator at the default size, touches on the same point answered the second, `git push --force origin main`; in the Mac's hosted window the second one's heading was 566 pt out of view when its buttons were live, under the same point, and so was the first one's when two went at once. In a hosted one scroll, a question that went from the end left it standing at its end. The largest size was not seen failing: the test stops at the default one.

The fifth version (da9bb658) also read the last request when those after it went, and an independent review found that an approval that came over a question moved nothing. Seen failing on it:

- **An approval comes over a question at whose Send answer the owner is**, on the Simulator with an approval and a question in the one scroll. The question still waiting, default size: its Allow once was live in view and its heading 47 pt over the edge. The question gone in the same update, largest size: the same, 538 pt over it. In a hosted Mac window with the real cards the approval was not at its top in five of six cases, over three lengths of command.
- **What is over a request gets shorter in the same update**, in a hosted Mac window with the real cards: with the first of three approvals shorter and the second gone, the third was not at its top. With the continuity banner gone and the first of two questions with it, the second one's title was 148 pt over the edge when its buttons were live.
- **The owner reads the first of three and the second is answered elsewhere:** the list went to the third.

The sixth version (a83c2875) decided every change from what is drawn, but two things were outside its rule. Seen failing on it:

- **An error comes under two approvals and a question, the first approval in view**, on the Simulator at the default size: the view went to its end, with 4 pt of the question's Send answer in view and its title 199 pt over the edge. A shorter error would leave more of the button.
- **The keyboard is put away with the owner at the end of a long approval**, in a hosted Mac window whose room goes from 120 to 200 pt: the view went to the approval's top.

With all of it in one scroll but no share kept from a long draft (dbf1fe62's sources without `FieldFirst`), a long draft at the largest size left the error 44.5 pt.

### Tests

| Command | Result |
| --- | --- |
| `ErrorNoticeTests/testAnErrorOnAShortPhoneLeavesTheFieldOverTheKeyboard`, main merged, the sources without `FieldFirst` | failed for its own reason: 44.5 pt left beside a long draft, 60 asked |
| The same with `FieldFirst` | passed |
| `ErrorNoticeTests/testALongDraftAloneIsAsTallAsItWas`' measure, on main's sources at 76f00091 | 179.7 pt on both phones |
| `./Scripts/test-ios-layout.sh --without-building`, once on dbf1fe62 in three turns: `ErrorNoticeTests` (14), `BannerLayoutTests` (3), `GlassComposerTests` (13), `CardAnswerLayoutTests` (24), `TabStripTests` (11), `TabSwipeTests` (3), `BackgroundPageTests` (16) | 84 of 84 passed, none skipped |
| `./Scripts/test-ios-layout.sh --without-building`, on a83c2875 in three turns: `ErrorNoticeTests` (19), `TabStripTests` (11), `GlassComposerTests` (13), `CardAnswerLayoutTests` (24), `RowPreviewLayoutTests` (11), `BannerLayoutTests` (3) | 80 of 81 passed, none skipped. `CardAnswerLayoutTests/testANewCardGrowsOnceTheRowsHaveMoved` failed once, below |
| `./Scripts/test-ios-layout.sh --without-building`, on efe99d12 in two turns: `ErrorNoticeTests` (21), and `GlassComposerTests` (13), `BannerLayoutTests` (3) and `CardAnswerLayoutTests/testANewCardGrowsOnceTheRowsHaveMoved` | 38 of 38 passed, none skipped. The first turn was run twice, below |
| `./Scripts/test-swift.sh --filter` with the changed views' suites and the Mac's docked requests (`RecoveryNoticeTests`, `DockedAnswerHoldTests`, `RequestsHeightTests`, `MacShellTests` and the composer's, new thread's, questions' and cards'), on efe99d12 | 437 tests in 48 suites passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | nothing printed |

- **Where there is room nothing moves.** At the default size the thread's notice has the frame it had (y 319.5, 160 pt tall). With no error a long draft at the largest size is 179.7 pt tall, as on main at 76f00091, on this phone and on one 82 pt shorter.
- **Known limit, accepted.** On its side with the keyboard up a phone leaves about 104 pt under the thread's header, and the field takes about 60. The field is whole. What stands over it is a strip that shows a card's edge and no words until it is scrolled or the keyboard is put away.
- **A refused start on an offline Mac, largest size:** the reason has the room, and the offline line almost none.
- **The rule holds for every change tried** (`DockedAnswerHoldTests/noRequestIsCutUnlessItStandsWhereItStood`, the pure rule). 314,880 changes of up to three approvals and a question: each added, removed, replaced and put in another order, in several heights, with a notice over the question and the room growing or shrinking in the same pass, from six offsets, with and without the owner scrolling meanwhile. After each, no request in view had its start cut off unless it was the one that was and stood where it stood, or was the one that was and nothing but the room had changed, and the scroll moved only where that was not so without it. As many again with an error that comes in the same pass, 60 or 300 pt tall: it was gone to, unless it would have cut a request whose first line was not in view, or past, just before, and then the view stopped at that one's top.
- **With the real cards** in a hosted Mac window: nine ways one of three goes or is replaced, six in which the owner stays with the one that is read, an approval over a question in three lengths, both ways, the banner that goes with a question, more room in a pass of its own that brings another request into view, more and less room with one long approval at its end, an error under three approvals, an error under one, from its top and from its end, and a scroll during the hold that is not undone. The list's change, its new size and its offset came as one event, logged there and not on the Simulator.
- **What a list of its own hid was not seen.** In a hosted window with plain boxes, a list that showed only the first of two requests became whole in the pass in which an error came: the view stopped at the second's top. Without reading the list's own view that case failed.
- **One frame.** On the Mac a turn of the wheel in the very frame in which the scroll goes is lost to it. A tenth of a second later it is not.
- **A first turn of the last run does not count.** It ran a test that was no longer in the build, from an earlier bundle on the Simulator, so what else in it was old is not known. The turn was run again, with the installed app and tests compared by checksum with the ones built.
- **One failure on a83c2875, not explained.** `testANewCardGrowsOnceTheRowsHaveMoved` saw a card in the thread list go 74 pt in a frame that came 116 ms late, more than its easing goes in that long. The busy Mac may be why. The branch changes nothing that the thread list draws. The test then passed eight times in a row, and its whole turn again, 37 of 37, on the same commit, and once more on efe99d12. It was not run on main beside this.
- **The Mac smoke target compiled** on a83c2875 (`build-for-testing`). It was not run.
- **Failures on the way.** Going to the next request by its id was lost on the Mac when the list had to end sooner than where it was scrolled to; by offset it is not. A far tab's page made the pager taller than its room (`ThreadPager`). In the one scroll a new error was not scrolled to, since `scrollTo` moves only the innermost scroll around its target. The least-room case twice failed by the test's own fault: a limit of 30 pt where the strip is 29.3, and a drag that began under the strip, on the field.
- **Not run.** A real iPhone, a real 667 pt phone, an iPad, for this or any earlier version (its thread uses the same view), and VoiceOver by ear. A finger that is dragging, or a list that is still slowing down, when the cards change was not tried on iOS. Nor were the Mac's pictures, the apps' builds and the full suites, which are left to CI.
