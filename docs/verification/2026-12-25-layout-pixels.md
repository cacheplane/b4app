## 2026-12-25: Screenshot comparison work

The Reduce Motion card-hide test captures the same 14 frames and makes the
same 25 comparisons. A temporary counter in the crop helper recorded 50 calls
on 7ede9c4e and 14 after the change. With that probe the Simulator reported
63.81 s and 23.67 s for the journey on the same iPhone 17 Pro, iOS 26.5.
The baseline deliberately failed only the new 14-call check. One run each
on a loaded Mac cannot predict a CI suite speedup.

Separately, compare two 816 by 1024 RGBA buffers 25 times in a debug Swift
executable. Fill both with 99 and set every 31st byte of the second, starting
at zero, to its index modulo 256. Run old, new, new, old. Summed fractions
matched exactly. Mean process CPU by clock() was 25.20 s before and 2.75 s
after. No crop or screenshot costs are in that measurement.
