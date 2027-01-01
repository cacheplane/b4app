## 2026-12-31: Hub operator command line, hub tests pass, live gate not yet run

The operator command line ([D-429](../decisions/D-429-hub-operator-cli.md)) is covered by fixture tests on a developer's Mac. It is not deployed, and nothing here has run on a hosted hub.

### What ran

From `Hub/`, on the code at `2637bdfc`, against a local PostgreSQL started by `Hub/scripts/test-db.sh`:

| Command | Result |
| --- | --- |
| `cargo test --workspace --locked` | 891 passed, 0 failed, 0 ignored |
| `cargo fmt --all -- --check` | Clean |
| `cargo clippy --workspace --all-targets --locked -- -D warnings` | Clean |

- **Apple is a fake in these tests.** No test contacts Apple.
- **No Swift test was run for this work,** which changes no app code. That the apps retry close code 4004 was read in `RelayLink.swift`, which stops only on 4000, 4001 and 4002. It was not exercised.
- **One flake, found and fixed.** During the build, one full run of the `b4hub` crate failed three `request_log` unit tests. Two tests in that module ran the logging middleware without installing the test subscriber, so they could reach a log callsite first and leave it switched off for the others. The code predates this work. Every test there now installs the subscriber first; only test code changed. The `b4hub` unit tests, run repeatedly, failed in 9 of 500 runs before the change, always these tests, and in none of 500 after it. `cargo test -p b4hub --lib --locked` also passed 30 times of 30.

### Not run

- The live gate below, on the test hub and on production.
- How the Mac and iPhone apps present a suspended account. They have no screen for it.
- `accounts delete` against Apple's real revocation endpoint.
- How long `accounts find` takes on a hub with many organisations.
- How long migration `0029` holds its locks on hosted data.

### The live gate

Nothing below has passed or failed. Run it on the test hub first, then on production when the owner approves. Fill in the result, date, hub digest and app builds for each step.

Setup: deploy the hub with migration `0029` ([runbook 15](../../Infra/README.md#15-accounts-find-suspend-sign-out-delete)). Make a throwaway account by signing up with an Apple ID in the app, not with `b4hub seed`, whose accounts cannot be deleted. Attach a real Mac and a real iPhone, sync a few threads, and set `B4HUB_OPERATOR` in the admin shell.

| # | Do | Expect | Test hub | Production |
| --- | --- | --- | --- | --- |
| 1 | `b4hub accounts find` part of the account's Apple email, then `accounts show` | One line for the account, then its sign-in methods and both devices | Not run | Not run |
| 2 | `accounts suspend` it with both apps open | Both links close and sync stops. Neither app signs out or loses a thread. Note what each app shows | Mac passes, on the owner's own account: the link closed, the app stayed signed in and kept its thread. Settings, Remote access read `Reconnecting to the hub… last error: refused (403)`; the main window showed nothing. iPhone not run | Not run |
| 3 | `accounts resume` it | Both apps reconnect and sync by themselves, with no sign-in | Mac passes: connected again in ten seconds with no sign-in. iPhone not run | Not run |
| 4 | `accounts sign-out` it | Both apps ask to sign in, and both devices are still listed by `devices list` without `revoked` | Not run | Not run |
| 5 | Sign both in again, then `devices revoke` the iPhone | The iPhone loses access; the Mac keeps syncing | Not run | Not run |
| 6 | `accounts delete` it with `--confirm` | `deleted <org>/<username>`. The Mac is signed out, `accounts find` no longer finds it, and the app is gone from the Apple ID's list of apps that use it | Not run | Not run |
| 7 | `operator log --org <slug>` with the deleted account's slug | The five changes, newest first, with the operator's name and no email address | Not run | Not run |

### Measurements to take

None has been taken.

- The migration: `SELECT execution_time / 1e9 FROM _sqlx_migrations WHERE version = 29`, in seconds, its waits for locks included.
- How long `b4hub accounts find` takes, with the number of organisations on the hub.
