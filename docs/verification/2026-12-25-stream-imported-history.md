## 2026-12-25: Stream native history and linked steps

A temporary probe used the adapter's fixture executable with a bound session and one valid user message. It appended either 8,192 file-history-snapshot records or 1,024 distinct user messages, each carrying 8,192 ASCII bytes. The files were 67,469,515 and 8,597,621 bytes. Each probe verified the number of items and the first identifier, plus the final identifier in the larger list. No live service or user data was used.

| Strict load, one fresh debug test process per file and version | CPU seconds | Peak RSS, MiB | Wall seconds |
| --- | ---: | ---: | ---: |
| 64.3 MiB, one displayed message | 2.134 → 0.597 | 290.0 → 152.6 | 4.027 → 1.130 |
| 8.2 MiB, 1,025 displayed messages | 0.457 → 0.175 | 182.7 → 163.8 | 2.328 → 0.630 |

The probe sampled process clock and monotonic time around loadSession, and getrusage(RUSAGE_SELF) after it. Peak includes test process startup and writing the fixture one record at a time. Wall time includes the fixture's account check. Each case ran once per version on a busy Mac. The retained items, validation state and largest record still require memory.

The old loader failed the new CRLF fixture in both ordinary and strict modes. The six sub-agent history tests passed after the change. The boundary test splits a four-byte scalar at 64 KiB and omits the final newline. It compares full projected items and checks a late malformed line, duplicate message ID and invalid UTF-8. A second malformed linked transcript for the same call must still fail a strict import.
