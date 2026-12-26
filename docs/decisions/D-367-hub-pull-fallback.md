## 2026-12-26 (Recover the CI database from a registry outage)

- **D-367 Start PostgreSQL inside the Hub job (amends D-315).** Use the official PostgreSQL 17 image from ECR Public first and the same major from Docker Hub only when the first pull fails. Bind only to loopback on the hosted runner. Check TCP readiness after the temporary socket-only server, then run the unchanged suite and remove the container even on failure. The Hub gate and deployment images stay unchanged.
