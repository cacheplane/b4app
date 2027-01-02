## 2027-01-01 (a connection's environment)

- **D-451 A connection that moves to another environment is announced, and its row is newer for it.** A managed project's agents belong to the environment of the project's folder, and follow it when an environment edit moves the folder. The coordinator stored the move and told only the hub. An open window kept the old environment until its next snapshot, so the agent was not offered in the new environment, and where the old one still stood it was offered there, in which the coordinator refuses a start.
  - **Each move is said** with a `connection.changed` that carries the whole row, as a rename's is (`EnvironmentService.alignConnections`).
  - **The row's `updatedAt` moves with it.** It did not, so on the phone, where the synced row is announced, a snapshot taken before the move could undo it (D-442's "Not covered"). The hub gets one more changed column for each move.
