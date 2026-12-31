# Contributing to Agent Workspace

For help using the app, start with the [setup guide](https://b4.run/docs/app/install) and [troubleshooting](https://b4.run/docs/app/troubleshooting).

## Report a problem

[Search existing issues](https://github.com/cacheplane/b4app/issues) first. For a new report, include your app and OS versions, installation method, the agent involved, and the shortest way to reproduce the problem. Say what you expected and what happened instead.

Issues are public. Remove account details, project paths, private source, conversation text, credentials and pairing codes. Please keep vulnerability details out of public issues.

## Make a change

- For docs, check links and headings in the rendered Markdown. A docs change alone needs no Xcode build.
- For app changes, start with [the source layout](docs/reference.md#layout) and [repository instructions](AGENTS.md). The [build guide](docs/reference.md#prerequisites-for-building-from-source) lists the toolchain and Xcode schemes.
- For the hub, see the [wire protocol](Hub/API.md) and the Rust test commands in [AGENTS.md](AGENTS.md#commands).

From a checkout on an Apple silicon Mac, a focused Swift test run looks like this.

```sh
./Scripts/fetch-postgres.sh
./Scripts/test-swift.sh --filter 'InlineProjectionTests|LeafBlockTests'
```

Choose a filter for your change. Ordinary tests use fixtures. Live tests can incur provider charges. Only use disposable sessions for those checks and follow the [cleanup instructions](docs/reference.md#manual-verification-cleanup).

Keep the pull request focused. Describe the user-visible change, list the checks you ran and include a redacted screenshot for visual changes. For changes to supported versions or architecture, update the [compatibility notes](docs/compatibility.md) or [decision log](docs/decisions.md) as appropriate.

Contributions to this project are under the [MIT license](LICENSE). Preserve existing third-party notices.
