## 2026-12-29 (removing a standalone connection)

- **D-401 Keep the connection identity for history when its owner removes it (extends D-231).** The Mac’s Settings confirmation and the CLI’s exact-ID command send the selected profile revision. Only the signed-in coordinator can remove the connection. Managed routes still leave with their project.
  - **When.** The coordinator refuses during an active check, login, creation, import or send. One database transaction checks the revision, open threads and outstanding work, including archived threads, before disabling the profile. The coordinator closes its observers and adapter and publishes the disabled row. The phone follows the synced enabled flag.
  - **What stays.** Archived threads read their stored history. The retained row keeps its credentials and identity. Removing a connection makes no upstream deletion or sign-out request. Adding the same executable again creates a fresh connection.
  - **Finding a removed connection.** Settings, the connection filter and new-thread choices show enabled connections. The CLI includes disabled rows with `connection list --all`.
