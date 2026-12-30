## 2026-12-29: Codex authentication checks

Regenerated the Codex 0.178.0 JSON schema in a temporary directory and
checked the account types and CLI login options. No provider account was
changed. The fixture gate covers billing selection, a warm thread changing
modes, discovery and preview, the default ChatGPT login across flavours, and the API connection over
the coordinator socket.

```sh
./Scripts/test-swift.sh --filter 'CodexAdapterTests|CodexAuthenticationBoundaryTests|RemediationTests|ConnectionCardTests|UsageStoreTests'
```

Live API billing is unverified. The fixture uses no real credentials and makes no inference
requests to OpenAI.

Switching from subscription to API billing clears the local reading and publishes an empty
reading for connected phones. The model drops cached readings and ignores late events.
The two regression tests failed on five assertions before the fix. The focused storage,
coordinator and UI run passed all 55 tests in six suites afterward, using fixtures.
