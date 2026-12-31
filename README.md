# Agent Workspace

Run **Codex, Claude Code, and B4 agents** side by side in a native Mac app. Approve short commands from the sidebar without leaving the conversation you’re reading.

**[Download for Mac ↓](https://github.com/cacheplane/b4app/releases/latest/download/Agent-Workspace.zip)** · [Homebrew](#install-on-mac) · [Docs](https://b4.run/docs/app) · [MIT license](LICENSE)

Apple silicon · macOS 26 Tahoe or later · Signed and notarized ZIP · Free to download

https://github.com/user-attachments/assets/a6d37bf7-a108-4692-b552-17d8714ee49d

**Turn on sound** to hear Brian Love add a refund tool to a B4 support bot and approve its first request on his Mac. [Watch the 1-minute demo with captions](https://b4.run/app#build-title)

## Install on Mac

[Download the ZIP](https://github.com/cacheplane/b4app/releases/latest/download/Agent-Workspace.zip), unzip it, and drag **Agent Workspace** to **Applications**. The [latest release](https://github.com/cacheplane/b4app/releases/latest) includes the SHA-256 checksum.

Prefer Homebrew? This also puts the `agent-workspace` CLI on your path.

```sh
brew tap cacheplane/tap
brew trust --cask cacheplane/tap/agent-workspace
brew install --cask cacheplane/tap/agent-workspace
```

The trust command applies only to this cask. Skip that line if your version of Homebrew doesn’t have `brew trust`.

## Start your first thread

1. Open **Agent Workspace** from Applications. Sign in with a passkey or Apple. An app account is required, even if you only use the Mac.
2. In **Settings → Connections**, add [Codex](https://b4.run/docs/app/codex) or [Claude Code](https://b4.run/docs/app/claude-code). They use the CLIs and logins on your Mac. Your provider’s plan or API charges still apply. You can also [connect a B4 agent](https://b4.run/docs/app/b4-agents) on a local or remote server.
3. Press **⌘N**, choose your agent and a project folder, and try this prompt.

> Where does this project start up? Show me the entry point and the first function it calls. Leave the files unchanged.

Expand the steps under the reply to check which files the agent read. When you have several threads going, select **Need you** to see outstanding questions and approvals.

[Explore a recorded conversation](https://b4.run/docs/app/first-conversation) · [Troubleshoot setup](https://b4.run/docs/app/troubleshooting)

## Pick up work on your iPhone

[Pair your iPhone](https://b4.run/docs/app/iphone) from **Settings → Remote access** on the Mac. You can read synced threads, answer questions, and review approvals. Keep your Mac awake and connected for remote actions.

## What syncs

Conversations you start in the app or explicitly import sync to your account’s hub. Other terminal sessions stay out of it. Conversation history can include code and command output. Agents may also send context to their providers.

Your Codex and Claude Code credentials stay with their runtimes. Syncing conversations doesn’t upload your project folder. B4 project sync is a separate opt-in.

[Accounts, privacy, and sync](https://b4.run/docs/app/accounts-and-data) · [Self-host the hub](docs/reference.md#run-your-own-hub)

## Developers

This repository contains the Swift apps for macOS and iOS, the Mac coordinator and CLI, and the Rust sync hub. The [B4 framework](https://github.com/cacheplane/b4run) lives in its own repository.

- [Build and test](docs/reference.md#build-and-test) · [Source layout](docs/reference.md#layout) · [Contributing](CONTRIBUTING.md)
- [CLI reference](docs/reference.md#cli) · [Compatibility](docs/compatibility.md) · [Release process](docs/release.md)
- [Report a bug or request a feature](https://github.com/cacheplane/b4app/issues/new/choose)

## License

[MIT](LICENSE) © Brian Love. [Third-party components](docs/licenses.md) retain their own licenses.
