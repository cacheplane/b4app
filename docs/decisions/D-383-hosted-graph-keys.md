## 2026-12-27 (LangSmith graph identity)

- **D-383 Bind a hosted graph key to each reviewed B4 agent.** Amends D-374.
  - The [Hello trial](../verification/2026-12-27-langsmith-hello.md) reached
    assistant discovery with `/hello#agent`, then failed at hosted schema
    lookup. Using `hello` in the same configuration let the tool run.
  - Both package versions keep canonical B4 keys in the report and Mac
    review. For v1 the config must use those keys unchanged. For v2 remove
    the leading slash and `#agent`, encode literal underscores as `_u`, then
    replace remaining slashes with `_s`. Reserve `_r` for the root.
    The order distinguishes `/team/help` from `/team_shelp`. Flattening
    filenames alone would conflate `/team/help` with `/team-help`.
  - The Mac checks the exact config for the declared version. A future
    submitter must resolve one assistant per reviewed hosted key, invoke
    its provider ID and correlate evidence to the original B4 key. Keep
    historical packages inspectable and require a fresh review to migrate.
    Local inspection continues to return `unverified`.
