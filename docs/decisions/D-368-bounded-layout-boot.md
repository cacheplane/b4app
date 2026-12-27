## 2026-12-26 (Bound Simulator readiness and poll visible controls)

- **D-368 Bound the final Simulator readiness wait on both paths.** Keep the initial early boot and cache warming intact. If a selected test Simulator stalls for ten minutes, shut down only that exact device and give one cold start five minutes. A second timeout or a command failure stops the job. Never restart another device or bypass the harness assertions.
