## 2026-12-26: What stands over the iPhone's message field in a small room

Checked on a Mac running macOS 26.5, against the layout harness on one Simulator, an iPhone 17 Pro on iOS 26.5. No iPhone, live provider or hub was involved, and neither app was launched. A 667 pt phone is an estimate: `LAYOUT_SHORTER=82` and `LAYOUT_WIDTH=375` (D-363). The room of a phone on its side is one too, `LAYOUT_SHORTER=283`; it was also looked at once on its side, by a temporary change to the harness that is not committed.

This record is for 1a395776. `GlassComposerTests`, `BannerLayoutTests` and `CardAnswerLayoutTests` were last run on 3a75bcbe. Main is merged up to 671d6a9d. It replaces the ones written for the earlier versions. Rows that name an earlier commit were run on that one.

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

The seventh version (efe99d12, reviewed as 291a81e3) held nothing when the scroll moved itself, and took a heading in view for the request read. Seen failing on it:

- **A running turn's line goes from under two approvals, the owner at the second's Allow once.** On the Simulator at the default size the first's Allow once was live 4 pt from where the second's had been, 0.4 s after the turn ended. In the iPhone's chain of views in a hosted Mac window a press on that point answered the first.
- **An error comes with only the second approval's heading in view**, in a hosted Mac window with the real cards: the second's Allow once was live where the first's had been, its command never drawn.
- **An error that was there from the start** took a long approval to its end at once, and **an error that was dismissed** took the owner from the end of one to its top.
- **The walk below:** 173 errors, and 104 other changes, after which a request's buttons were in view whose words never were, and 68 after which live buttons were where another's had been.

The eighth version (3a75bcbe, reviewed as 7706d773) held nothing when the parts went from lists of their own to the one scroll or back. Seen failing on it, in a hosted Mac window with the real cards in the iPhone's arrangement: a line came under an approval and a question, the approval's Allow once was live where the question's Send answer had been, and a press there answered the approval. When the line went, the answers were live at once too.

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
| `./Scripts/test-ios-layout.sh --without-building`, on 3a75bcbe in three turns, the installed app and tests compared by checksum with the ones built: `ErrorNoticeTests` (22), `GlassComposerTests` (13) and `BannerLayoutTests` (3), and `CardAnswerLayoutTests` (24) | 62 of 62 passed, none skipped |
| The same with `ErrorNoticeTests` alone, trimmed (below), on 0c77e813 | 15 of 15 passed, none skipped, in 5.7 minutes with the Mac at a load of 25 to 70 |
| `DockedAnswerHoldTests` and `DockedRuleTests` with the hosted test that was added | 22 tests in 2 suites passed |
| On 1a395776, which holds the answers at a change of arrangement: the unit suites below | 445 tests in 49 suites passed |
| The same commit, `ErrorNoticeTests` (15), by checksum the ones built | 15 of 15 passed, none skipped, in 8.4 minutes with the Mac at a load of 300 to 1000 |
| `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'` (`test_ci_scope.py` is one of them) and `actionlint`, with the layout job's limit at 90 minutes | 97 tests passed, and nothing printed |
| `./Scripts/test-swift.sh --filter` with the changed views' suites and the Mac's docked requests (`RecoveryNoticeTests`, `DockedAnswerHoldTests`, `RequestsHeightTests`, `MacShellTests` and the composer's, new thread's, questions' and cards', and `DockedRuleTests`), on 3a75bcbe | 443 tests in 49 suites passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | nothing printed |

- **Where there is room nothing moves.** At the default size the thread's notice has the frame it had (y 319.5, 160 pt tall). With no error a long draft at the largest size is 179.7 pt tall, as on main at 76f00091, on this phone and on one 82 pt shorter.
- **Known limit, accepted.** On its side with the keyboard up a phone leaves about 104 pt under the thread's header, and the field takes about 60. The field is whole. What stands over it is a strip that shows a card's edge and no words until it is scrolled or the keyboard is put away.
- **A refused start on an offline Mac, largest size:** the reason has the room, and the offline line almost none.
- **The rule holds over a long walk** (`DockedRuleTests`, the pure rule and what it remembers). 40,000 walks of eight steps, the same each time: approvals that come, go and take another's place, the height over the last one, the room, a line and an error under them, and the owner's scrolling. The test keeps its own account of what was in view, by the first line of what each request asks, and of where buttons stood. After each change no buttons were in view whose words never had been, and no live ones were where another's had stood. The owner's scrolling was never undone and held nothing. On the way it found two faults that the examples did not: a drawing that the scroll left in the pass that made it counted as read, and a request the owner had only cut by its end counted as read.
- **`ErrorNoticeTests` was cut from 22 tests to 15.** It took 14.8 minutes on this Mac, and the hosted job was cancelled at its limit. What went is shown by the hosted tests with the real cards: the second and the last of three answered (`theRequestThatIsCutIsSeenFromItsTop`), the owner who stays with the first (`theOneThatIsReadStays`), the approval that comes as its question goes (`anApprovalOverAQuestionIsReadBeforeItCanBeAnswered`), and the largest size of two of them. For that one a hosted test was added first, `theNextInTheOneScrollIsSeenFromItsTop`: with the rule's moves turned off all three of its cases failed. The error from the end of the only approval, the pending approval and the refused start are now parts of other tests' launches. Most errors are made by a signal to the harness, one still by a pick from the `/` list. No longer looked at there: the details of the error that has a remedy at the largest size, a long draft under the error that has none, and the way back up from an error to an approval at the largest size.
- **A touch within the second.** On a busy Mac a test's touch reached the app 1.2 s after an approval came, when the hold was over, and answered it, as an ordinary press does. The two tests that touch at once now read from the harness how long after the change was drawn the touch lifted, by the app's clock, and judge only one within the second. In the last run they were 0.17 and 0.27 s. On 291a81e3's sources the line's test, so changed, failed: a touch 0.32 s after answered the first approval.
- **With the real cards** in a hosted Mac window: nine ways one of three goes or is replaced, six in which the owner stays with the one that is read, an approval over a question in three lengths, both ways, the banner that goes with a question, more room in a pass of its own that brings another request into view, more and less room with one long approval at its end, an error under three approvals, an error under one, from its top, from its end and from the first drawing, an error dismissed, a heading alone in view, a move that holds the answers and a rest at the end that does, a change between lists of their own and one scroll, held both ways in the layout that changes, in three sizes, and a scroll during the hold that is not undone. The list's change, its new size and its offset came as one event, logged there and not on the Simulator.
- **What a list of its own hid was not seen.** In a hosted window with plain boxes, a list that showed only the first of two requests became whole in the pass in which an error came: the view stopped at the second's top. Without reading the list's own view that case failed.
- **One frame.** On the Mac a turn of the wheel in the very frame in which the scroll goes is lost to it. A tenth of a second later it is not.
- **A first turn on efe99d12 does not count.** It ran a test that was no longer in the build, from an earlier bundle on the Simulator, so what else in it was old is not known. The turn was run again, with the installed app and tests compared by checksum with the ones built.
- **One failure on a83c2875, not explained.** `testANewCardGrowsOnceTheRowsHaveMoved` saw a card in the thread list go 74 pt in a frame that came 116 ms late, more than its easing goes in that long. The busy Mac may be why. The branch changes nothing that the thread list draws. The test then passed eight times in a row, and its whole turn again, 37 of 37, on the same commit, and in its whole class on efe99d12 and on 3a75bcbe. It was not run on main beside this.
- **The Mac smoke target compiled** on a83c2875 (`build-for-testing`). It was not run.
- **Failures on the way.** Going to the next request by its id was lost on the Mac when the list had to end sooner than where it was scrolled to; by offset it is not. A far tab's page made the pager taller than its room (`ThreadPager`). In the one scroll a new error was not scrolled to, since `scrollTo` moves only the innermost scroll around its target. The least-room case twice failed by the test's own fault: a limit of 30 pt where the strip is 29.3, and a drag that began under the strip, on the field.
- **The walk has one scroll and no lists in it.** So it does not reach a change of arrangement; the hosted test does.
- **By reading, not tried.** When the keyboard goes, the whole dock moves on the screen with it, and nothing is held for that unless a scroll in it moves too.
- **Not run.** A real iPhone, a real 667 pt phone, an iPad, for this or any earlier version (its thread uses the same view), and VoiceOver by ear. A finger that is dragging, or a list that is still slowing down, when the cards change was not tried on iOS. Nor were the Mac's pictures, the apps' builds and the full suites, which are left to CI.
