## 2026-12-17: Swift WebSocket replay against published 0.15.10

**Authenticated loopback passed.** The isolated Swift adapter ran on macOS against a disposable Node 24 server with a fresh SQLite database. The ten installed B4 packages matched their 0.15.10 registry URLs and integrity values. The 21 public npm archives matched the [release manifest](https://github.com/cacheplane/b4run/releases/download/v0.15.10/manifest.json) and sealed release archives for `d665fb556d15e30a0ff46cdd61e61514cbf07c77`.

- The server required a fresh bearer. Anonymous Thread search returned 401. The [streaming probe](../../Tests/B4Runtime/README.md#coordinator-qualification) passed in 6.328 seconds at `b333fff9` with two successful OpenAI `gpt-5.4-mini` requests.
- On the first turn the client opened SSE and subscribed over WebSocket before submitting. It disconnected the socket after the started event, verified the streamed reply, receipt and successful Run, then restored the original subscription on a new socket. Running and completed replayed in order with advancing event IDs for the same generation, Run and turn.
- The second turn used the harmless multi-step lookup route to allow interruption. The recovered Run was interrupted and settled with `user_stop`, no uncertain effects and no pending requests. The first Run remained successful.

The server bound only to loopback and used HTTP and WS. [Separate Node TLS checks](https://github.com/cacheplane/b4run/blob/9db7726220a33fc106c24aaa939201c0ed24e68b/docs/superpowers/reports/2026-12-17-agent-protocol-https-wss.md) also used loopback. Remote HTTPS and WSS, signed Mac, physical phone and staged hub acceptance remain open. Production execution and the hub minimum are unchanged.
