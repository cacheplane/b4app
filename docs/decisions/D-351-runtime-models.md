## 2026-12-24 (runtime model selection)

- **D-351 Offer Fable only on compatible runtimes (amends D-183).** The Mac adds the optional `fable` alias to the choices it mirrors to the phone when it detects Claude Code 2.1.321 or newer, the [minimum for Fable 5.2](https://code.claude.com/docs/en/model-config#work-with-fable). Older and unknown versions keep Opus, Sonnet and Haiku in their existing order. The CLI still controls the default model and account access. Codex choices continue to come from `model/list` so the app follows the installed runtime and its account.
