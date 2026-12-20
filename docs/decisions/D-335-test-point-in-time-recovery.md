## 2026-12-19 (test database recovery)

- **D-335 Keep seven days of point-in-time recovery on the test Hub.** Amends D-326 and D-333. Keep the daily AWS Backup selection and its 35-day lifetime independent of the RDS restore window. Test has no cross-region copy.
  - Moving retention across zero interrupts database service. Make the transition during an agreed maintenance window with an available encrypted snapshot and no unrelated pending changes. Keep Terraform's deferred application behavior. Check the actual retention, restore window and Hub readiness after the change.
  - Prove recovery using an explicit time after the first automatic snapshot in a private, encrypted, temporary instance. Compare the migration ledger and each tenant's ordered changes through the restored sequence. Keep the service on its original database and delete the scratch resources. Verify the scheduled job separately by plan and rule.
