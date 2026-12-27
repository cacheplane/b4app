## 2026-12-26: What stands over the iPhone's message field in a small room

Checked on a Mac running macOS 26.5, against the layout harness on one Simulator, an iPhone 17 Pro on iOS 26.5. No iPhone, live provider or hub was involved, and neither app was launched. A 667 pt phone is an estimate: `LAYOUT_SHORTER=82` and `LAYOUT_WIDTH=375` (D-363). The room of a phone on its side is one too, `LAYOUT_SHORTER=283`; it was also looked at once on its side, by a temporary change to the harness that is not committed.

This record is for da9bb658, with main merged up to 50f5b638. It replaces the ones written for the earlier versions. Rows that name an earlier commit were run on that one.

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

With all of it in one scroll but no share kept from a long draft (dbf1fe62's sources without `FieldFirst`), a long draft at the largest size left the error 44.5 pt.

### Tests

| Command | Result |
| --- | --- |
| `ErrorNoticeTests/testAnErrorOnAShortPhoneLeavesTheFieldOverTheKeyboard`, main merged, the sources without `FieldFirst` | failed for its own reason: 44.5 pt left beside a long draft, 60 asked |
| The same with `FieldFirst` | passed |
| `ErrorNoticeTests/testALongDraftAloneIsAsTallAsItWas`' measure, on main's sources at 76f00091 | 179.7 pt on both phones |
| `./Scripts/test-ios-layout.sh --without-building`, once on dbf1fe62 in three turns: `ErrorNoticeTests` (14), `BannerLayoutTests` (3), `GlassComposerTests` (13), `CardAnswerLayoutTests` (24), `TabStripTests` (11), `TabSwipeTests` (3), `BackgroundPageTests` (16) | 84 of 84 passed, none skipped |
| `./Scripts/test-ios-layout.sh --without-building`, on da9bb658 in three turns: `ErrorNoticeTests` (18), `TabStripTests` (11), `GlassComposerTests` (13), `CardAnswerLayoutTests` (24), `RowPreviewLayoutTests` (11) | 77 of 77 passed, none skipped |
| `./Scripts/test-swift.sh --filter` with the changed views' suites and the Mac's docked requests (`RecoveryNoticeTests`, `DockedAnswerHoldTests`, `RequestsHeightTests`, `MacShellTests` and the composer's, new thread's, questions' and cards'), on da9bb658 | 434 tests in 48 suites passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | nothing printed |

- **Where there is room nothing moves.** At the default size the thread's notice has the frame it had (y 319.5, 160 pt tall). With no error a long draft at the largest size is 179.7 pt tall, as on main at 76f00091, on this phone and on one 82 pt shorter.
- **Known limit, accepted.** On its side with the keyboard up a phone leaves about 104 pt under the thread's header, and the field takes about 60. The field is whole. What stands over it is a strip that shows a card's edge and no words until it is scrolled or the keyboard is put away.
- **A refused start on an offline Mac, largest size:** the reason has the room, and the offline line almost none.
- **Requests go from the end, with none after them** (`DockedAnswerHoldTests`, in a hosted Mac window with three approvals of 806 pt in a list of 240; `ErrorNoticeTests` on the Simulator, in the list's own scroll and in the one scroll). Where the shorter list could not stay, the one now last was at its top when its buttons came live. One shorter than the list was whole at the list's end. Two at once, the only one, and the last one over a question are covered.
- **Nobody is taken away from a request.** Read from the first or the second, the scroll's offset was the same after the third went; so was the first card's place on the Simulator. These passed before the change too. With the rule changed to go every time, the four hosted cases failed.
- **Failures on the way.** Going to the next request by its id was lost on the Mac when the list had to end sooner than where it was scrolled to; by offset it is not. A far tab's page made the pager taller than its room (`ThreadPager`). In the one scroll a new error was not scrolled to, since `scrollTo` moves only the innermost scroll around its target. The least-room case twice failed by the test's own fault: a limit of 30 pt where the strip is 29.3, and a drag that began under the strip, on the field.
- **Not run.** A real iPhone, a real 667 pt phone, an iPad, for this or any earlier version (its thread uses the same view), and VoiceOver by ear. Nor were the Mac's pictures, the apps' builds and the full suites, which are left to CI.
