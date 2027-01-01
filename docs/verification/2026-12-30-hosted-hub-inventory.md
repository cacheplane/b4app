## 2026-12-30: Hosted hub inventory against the architecture document

[Architecture, "Current state"](../deployment-architecture.md#current-state-inspected-2026-12-30)

A read-only inventory of both hub accounts, compared with `Infra/` at `97999020` and with the dated design. No resource, secret value, service or database was changed, and no Terraform was run. All times are UTC.

### Method

- The operator's `b4hub-test` and `b4hub-prod` CLI profiles, `us-east-2`, with `describe`, `list` and `get` calls only: EC2 networking, ELB, ACM, WAF, RDS, ECR, Secrets Manager (names and change dates only), ECS, IAM, CloudWatch Logs and alarms, SNS, EventBridge, Budgets, AWS Backup, S3, KMS, Lambda, API Gateway, CloudFormation and Cost Explorer. The production copy vault and key were read in `us-west-2`.
- `GET /readyz` on both public hostnames, and DNS resolution of both names.

### Result

- Every resource `Infra/modules/hub` and `Infra/bootstrap` declare was found in both accounts with the declared settings, and nothing undeclared was found apart from each account's default VPC and `OrganizationAccountAccessRole`.
- Both hostnames resolved to their load balancers and returned 200 with current migrations, a healthy relay and minimum client protocol 2.
- Test served revision 73 on one task. Production served revision 14 (`hub-v0.8.0`) on two tasks with both targets healthy. All seven alarms in each account were `OK`.
- Test had 7 days and production 14 days of point-in-time recovery with no pending modification. Each daily plan had one database assigned and a completed point from the 06:00 run of this date; the `us-west-2` vault held 30 copies with the newest from the same run.
- Spend for December 1 to 29 was $79.01 in test and $95.22 in production, against budgets of $70 and $80.

### Not checked

- Database contents, the migration ledger and secret values. The recovery points were listed, not restored; the last restore drills are in the [December 20](2026-12-20-hub-recovery-readiness.md) and [December 21](2026-12-21-hub-080-production.md) records.
- Vercel DNS records other than what resolution shows, GitHub Environment protection rules, the management account and its Organization policies.
- Whether the test image matches the current `main`.
- The B4 Projects hosted beta stack, which was not present in either account.
