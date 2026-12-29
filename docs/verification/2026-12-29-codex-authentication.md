## 2026-12-29: Codex authentication checks

Regenerated the Codex 0.178.0 JSON schema in a temporary directory and
checked the account types and CLI login options. No provider account was
changed. The fixture gate covers billing selection, a warm thread changing
modes, discovery and preview, hosted builds, and the API connection over
the coordinator socket.

```sh
./Scripts/test-swift.sh --filter 'CodexAdapterTests|CodexAuthenticationBoundaryTests|RemediationTests'
```

Live API billing and B4 OAuth are unverified. OAuth requires OpenAI
authorization. The fixture uses no real credentials and makes no inference
requests to OpenAI.
