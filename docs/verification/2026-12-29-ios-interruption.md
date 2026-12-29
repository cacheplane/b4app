## 2026-12-29: Measure iOS card growth after both rows settle

High reliability impact, medium risk. Two hosted cases had too few frames or too little growth left to make a judgment. The incoming card can settle while the next row still has 9 points to move.

Measure from the time both the inserted card and the growing row's top have arrived. Keep all subsequent frames. Run smooth and interrupted growth at the normal 0.32 seconds first. Only an inconclusive observation retries with the harness growth stretched to 3.2 or 6.4 seconds. Scale the expected curve with it. System row insertion, the answer hold, gap checks and jump failures stay in effect. The app keeps its original duration.

With a temporary 450 ms delay before raising the second approval, the old interrupted test passed in 28.07 seconds then skipped in 43.16. The new test passed in 25.43 and 23.83 seconds. A replay measured 7 → 25 points of post-insertion travel and still rejected the 25-point jump. A slower fallback can take longer per attempt.

After removing the delay, seven focused Simulator tests passed without skips. Interrupted growth took 8.19 seconds. Both default timing checks, Swift format and diff checks passed.
