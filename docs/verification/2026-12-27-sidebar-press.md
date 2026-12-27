## 2026-12-27: One mouse-down for a held New thread button

The [earlier fix](2026-12-26-queue-test-waits.md) lets the window consume the
press after the app sees it. The test still sent the mouse-down on every
layout pass. Counting deliveries on main at 50f5b638 failed the one-press
assertion at both scales. The test sent three events at 2× and two at 1×.

The test now sends the press once and maintains the button highlight as the
view redraws. It checks the delivery count, the return to rest and the same
ink and fill comparisons with a held tile. The layout deadline is unchanged.

Twelve fresh test processes each passed both scales, the CLI symlink into a
production bundle and the single remote draft arriving during the idle window.
These are local fixtures. They exercise neither a system-wide installation
nor a physical phone.
