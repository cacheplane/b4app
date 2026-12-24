## 2026-12-24 (Thread stream compatibility)

- **D-355 Read the final Thread stream extensions under B4 v1 (extends D-240).** Accept the 0.0.20, 0.0.21 and 0.0.22 grammar declarations with the existing capability checks. Send the 0.0.22 preference only on negotiated Thread observation and WebSocket connections. The 0.0.20 server can ignore the header. Generic connections omit it. Reserve the header against custom authentication.
  - An answer signal names interrupts to refresh. A suspended message can still require continuation. The coordinator reloads authoritative state and reconciles receipts as before. The signal alone cannot grant a tool, settle a turn, continue execution or move the durable cursor.
  - Keep Hub minimums, account ownership and deployment gates separate from this reader change.
