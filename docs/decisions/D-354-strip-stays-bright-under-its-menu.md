## 2026-12-24 (iPhone tab strip under its own menu)

- **D-354 The iPhone's tab strip does not rest while something of UIKit's covers it (amends D-336).** The strip rested 2.5 s after the last touch on it, also while a tab's long-press menu was open. Dimming then cancelled a touch on the menu: "Close tab" did nothing and the menu stayed. When the 2.5 s run out, the strip now looks at what lies over it, and starts them over while that is not one of the app's own views. After the menu has closed it rests within 2.5 s, as before.
  - D-336 put the dimming outside each tab's button so that it would not drop such a tap. That was not enough: the touch was still cancelled when it was down as the strip dimmed.
  - A sheet over the strip keeps it bright too. Nobody sees the strip there, and it needs no second rule.
  - What covers the strip is read by a hit test at its middle, the rule `TouchWatch` already uses for a touch. SwiftUI does not say when a context menu is open.
  - See [the trace and the checks](../verification/2026-12-24-tab-menu-touch-as-the-strip-rests.md). It was not tried on a physical iPhone.
