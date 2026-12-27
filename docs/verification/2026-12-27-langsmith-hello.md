## 2026-12-27: Private LangSmith Hello trial and Mac package review

**Result.** The hosted agent ran successfully with a one-key change.
The Mac deployment gate remains open. The temporary API client used in
this trial is separate from the app. No product submission or recovery
behavior has been qualified.

**Trial.** A trusted synthetic project used the B4.run CLI, SDK and
LangChain adapter 0.15.16 and LangGraph SDK 1.11.2. The build requested
Node 24 and used `npm ci --ignore-scripts`. The effective hosted Node
version remains unconfirmed. The US Small Serverless deployment had
sharing disabled. Only runtime secrets were bound. The local packer
ran without deployment credentials.

- In the original config, discovery found the assistant for `/hello#agent`
  but the JavaScript runtime returned a schema lookup 404. The owner run
  ended in error despite a successful HTTP response.
- Changing only the config key to `hello` resolved schema lookup. Two
  attempts then encountered a model spending limit. A subsequent retry
  of the same archive completed on the expected active revision.
- GPT-5.4 mini made one `greet` call for Ada. The invocation and saved
  thread both showed four messages, the matching tool result with its
  build marker and the reply “Hello, Ada!”.
- Owner stamps were set by the server. Owner reassignment failed with
  403. An authenticated second user could create a thread and could not
  find the owner's thread in search. Read, update and run on that thread
  returned 401 without authentication and 404 for the second user.
  The failed attempts created no runs.
- The reviewed stage SHA-256 was
  `1aa00427f7cdf3f223b85c2056e2aaac96512ac806d41e929d8a5c68f44ff977`.
  The local archive SHA-256 was
  `f18e43ab6e0d4f76b7dc1025f8adf0c87bc91253064906bc1469b1140ad44409`.
  A separate review matched the files, serving revision, marker, denial
  matrix and cleanup against sanitized observations. Provider receipts
  and private workspace identifiers stay outside the repository.
- Removed the test threads, all six temporary servers including two
  upload preflights, their linked traces and 18 companion projects.
  Final inventory showed zero servers and zero trace projects. The
  initial estimate was $0.02–$0.04 plus possible trace overages. The
  successful turn used 383 input and 24 output tokens. Final billing
  was still pending at cleanup.

**Mac verification.** [The v2 packer](https://github.com/cacheplane/b4run/pull/1239)
reproduced all 12 uploaded paths, file contents and executable flags
from the same inputs. The stage digest matched. The development CLI
accepted the v1 and v2 packages for both examples. It rejected all
four mismatches across examples and versions. The four deployment
suites passed 26 tests and strict Swift formatting passed.

**Offline regression.** Rehearse both framework examples using the
`test/agent-releases/README.md`. Inspect the untouched stage and report
with the [Mac review procedure](2026-12-26-langsmith-package-review.md).
Expect the canonical route and `unverified`. Run
`./Scripts/test-swift.sh --filter Deployment` to exercise both versions
and invalid bindings. Keep the live trial out of CI.

**Remaining work.** Pin the product client, check the actual runtime and
dependency versions and exercise submission, observation and recovery
against a fresh authorized receipt. Only Hello ran live. Release Notes,
repeat deployment and cross-device status remain separate checks.
