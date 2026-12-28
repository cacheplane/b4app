## 2026-12-28 (the Mac thread: one card, one line, one field)

- **D-397 The Mac thread's card, its rows and the conversation over them move as one sheet (builds on D-393 to D-396).** The seventh stage of the redesign (`docs/superpowers/specs/2026-12-27-mac-thread-card-design.md`), behind the same switch. The iPhone and iPad are unchanged.
  - **One spring** (`.smooth`, 0.35 s) for places and one fade (0.2 s) for words, marks and colours, in `CardMotion`. The sidebar keeps its own ease-out.
  - **Rows open by their real height**, laid out whole, held to the card's bottom and cut. So an approval opens a gap under its step: everything over it rises, and the steps under it and the buttons in it never move. SwiftUI takes a removed view out of its stack's layout at once whatever its transition, so `ClosingRows` keeps a row that has gone until it has closed.
  - **The card and the field are inset in the transcript** instead of standing under it. The scroll view then keeps the end of the conversation at one distance from the card in every frame, with no correction afterwards.
  - **A turn's end** is marked on a card that stands still. After half a second the card closes, the messages fold and the line opens under the reply in one movement. For a reader who has scrolled back only the card closes; the messages fold when they return, those of every turn that ended meanwhile, or when "Show in Transcript" asks for a step of theirs.
  - **A command stays up for a second** before the next of several quick ones replaces it. A word about the turn itself does not wait.
  - **The answers' hold** is a second from when the movement ends, 1.35 s in all.
  - **Call beyond the spec:** the line fades in at its place under the reply with a mark of its own. The card's last mark does not travel there: in a short thread the two places are far apart, and the design rules out a morph between separate views.
