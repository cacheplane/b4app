# Infrastructure

Terraform for the hosted hubs on AWS: two accounts (`b4hub-test`, `b4hub-prod`) in one Organization, region `us-east-2`, applied by GitHub Actions over OIDC from `cacheplane/b4app`. Terraform is pinned in `.terraform-version`; linting is `tflint` with `.tflint.hcl`. Before committing: `terraform fmt -check -recursive Infra`, then in each root `terraform validate`, `tflint --config ../.tflint.hcl`, and `terraform test`.

Contents: [Bootstrap runbook](#bootstrap-runbook) · [Boundary rules](#boundary-rules-for-later-roots) · [Environment roots](#environment-roots) · [First apply and DNS](#first-apply-and-dns) · [CI and plan comments](#ci-and-reading-a-plan-comment) · [Alarm notifications](#alarm-notifications) · [Operator runbooks](#operator-runbooks): [2 database owner](#2-bootstrap-the-database-owner) · [3 sign-in secrets](#3-set-the-sign-in-secrets) · [4 first deploy](#4-first-deploy) · [5 deploy a digest or roll back](#5-deploy-a-given-digest-or-roll-back) · [6 enroll a device](#6-enroll-a-device-before-sign-in-is-live) · [7 rotate a secret](#7-set-or-rotate-a-secret) · [8 restore drill](#8-restore-drill-monthly) · [9 incidents](#9-incident-basics) · [10 recreated ALB](#10-the-alb-was-recreated) · [11 GHCR cleanup](#11-ghcr-cleanup) · [12 chart release](#12-chart-release)

| Root | Purpose |
| --- | --- |
| `modules/hub/` | The hub's network, edge, data, compute, and observability. Not applied directly; the two roots below call it. |
| `envs/test/`, `envs/prod/` | One root per account. They differ only in hostname, backup retention and copy region, log retention, and budget. |
| `bootstrap/` | Applied by hand once per account: state bucket, GitHub OIDC provider, and the `plan`, `infra`, and `deploy` roles CI assumes. |

## Bootstrap runbook

Do this one account at a time: finish steps 3 to 5 for `test` before starting `prod`. Every account starts from a clean `.terraform` and local state, and gets its own backend values, so nothing is shared between the two applies.

1. **Accounts.** cacheplane already has an AWS Organization (`o-63b985q63d`, all features enabled; management account "cacheplane Management Account", `091823298178`), so do not create a second one: AWS allows one Organization per management account, and an OU is the grouping. The `b4run` OU (`ou-nrev-p1ta3hem`) exists under the root for the hub accounts. In the management account create the two member accounts `b4hub-test` and `b4hub-prod` inside it (Organizations, AWS accounts, Add an AWS account, Create), each with a unique email (for example `aws+b4hub-test@cacheplane.ai`) and the IAM role name left as `OrganizationAccountAccessRole`. Turn on MFA for the management account root user and do not use root afterwards.
2. **CLI access.** IAM Identity Center is already enabled as an organization instance in `us-east-1` (identity source: AWS Builder ID; delegated administrator: the "cacheplane Identity Delegated Admin" account, `895757147641`). It has no permission sets: the owner reaches the management account through IAM's account access manager, which assigns the existing `AccountFullAccessRole` (`AdministratorAccess`) to the Identity Center user. The two member accounts need no assignment of their own: each was created by Organizations with `OrganizationAccountAccessRole`, which trusts the management account, so the CLI reaches them by assuming that role from a management-account session. The AWS CLI must be 2.32 or newer for `aws login` (the Intel `.pkg` install from 2022 is not; `brew install awscli` puts a current arm64 build first on `PATH`). Sign the CLI in once, then add the two profiles (nothing long-lived is stored: `aws login` keeps a refresh token for the console session, at most 12 hours, and renews the temporary credentials itself):

   ```bash
   aws login --profile cacheplane-mgmt      # opens the browser; pick the management account session
   aws sts get-caller-identity --profile cacheplane-mgmt
   ```

   ```ini
   # ~/.aws/config
   [profile cacheplane-mgmt]
   login_session = <written by aws login>
   region = us-east-1

   # Terraform and the other SDKs cannot follow a login_session source profile,
   # so the profile they use delegates to the CLI through credential_process.
   [profile b4hub-test-role]
   role_arn = arn:aws:iam::355069727528:role/OrganizationAccountAccessRole
   source_profile = cacheplane-mgmt
   role_session_name = b4hub-test
   region = us-east-1

   [profile b4hub-test]
   credential_process = /opt/homebrew/bin/aws configure export-credentials --profile b4hub-test-role --format process
   region = us-east-1

   # b4hub-prod-role and b4hub-prod: the same with 268895852483
   ```

   `aws sts get-caller-identity --profile b4hub-test` (and `b4hub-prod`) must answer with that account's id. When a command fails with an expired token, run the `aws login` line again; `aws login --remote` prints the URL and asks for the code instead of opening a browser. Turn on MFA for the Builder ID.
3. **Apply bootstrap** (shown for `test`; do the whole of steps 3 to 5 for `test`, then repeat them for `prod` with `ENV=prod`):

   ```bash
   export ENV=test                            # prod: ENV=prod
   export AWS_PROFILE=b4hub-$ENV
   aws login --profile cacheplane-mgmt        # only when the session has expired
   cd Infra/bootstrap
   rm -rf .terraform terraform.tfstate*       # nothing carried over from the other account
   terraform init
   terraform apply -var environment=$ENV
   ```

   The state is local (`terraform.tfstate` in this directory) for this first apply. The S3 bucket name `b4hub-<env>-tfstate` is global; if it is taken, the apply fails and the name needs a suffix (change `local.state_bucket`). Capture the outputs now, while the backend is still local:

   ```bash
   STATE_BUCKET=$(terraform output -raw state_bucket)
   STATE_KMS_KEY_ARN=$(terraform output -raw state_kms_key_arn)
   terraform output                           # note the three role ARNs for step 4
   ```
4. **Record the role ARNs** as GitHub repository variables (Settings, Secrets and variables, Actions, Variables; they are not secrets, ARNs are not sensitive): `AWS_ROLE_PLAN_TEST`, `AWS_ROLE_INFRA_TEST`, `AWS_ROLE_DEPLOY_TEST` from `plan_role_arn`, `infra_role_arn`, `deploy_role_arn`, and the `_PROD` equivalents from the prod account. Create the `production` GitHub Environment with required reviewers and with deployment branches and tags limited to `main` and `hub-v*`. The prod `infra` and `deploy` roles trust any job that declares `environment: production`, so without those rules any branch that does so could reach prod after a reviewer's approval.
5. **Move the bootstrap state into the bucket.** Edit `Infra/bootstrap/versions.tf` and uncomment the partial `backend "s3" { use_lockfile = true }` block, then, in the same shell (the variables from step 3 must still be set):

   ```bash
   terraform init -migrate-state \
     -backend-config=bucket=$STATE_BUCKET \
     -backend-config=key=bootstrap.tfstate \
     -backend-config=region=us-east-2 \
     -backend-config=kms_key_id=$STATE_KMS_KEY_ARN \
     -backend-config=encrypt=true
   ```

   Answer `yes` to copy the existing state. The key ARN is required: the bucket policy refuses any write that is not SSE-KMS, and `encrypt = true` alone sends AES256. It must be the full ARN (`arn:aws:kms:...:key/...`), as in every `kms_key_id` below: an alias or a bare key id is refused by the bucket policy, which compares the header with the state key's ARN. Verify, and only then clean up:

   ```bash
   terraform plan -var environment=$ENV       # must report: No changes
   git checkout -- versions.tf                # back to the commented block
   rm -rf .terraform terraform.tfstate*       # drop the now-stale local state
   ```

   If the plan shows anything to create, stop: the migration did not carry the state over, and the local `terraform.tfstate` is still the only copy. Then go back to step 3 for the other environment (`ENV=prod`, profile `b4hub-prod`).

**Re-apply bootstrap for an older account.** The `deploy` role gained `secretsmanager:DescribeSecret` on `b4hub/*` and `ec2:DescribeSecurityGroups` after the first bootstrap design. An account bootstrapped before that fails its first deploy with `AccessDenied` on one of those calls. Re-apply from a clean checkout of `main`, with the backend of step 5 (the bootstrap state lives in the bucket):

```bash
export ENV=test                            # prod: ENV=prod
export AWS_PROFILE=b4hub-$ENV
aws login --profile cacheplane-mgmt     # only when the session has expired
cd Infra/bootstrap
rm -rf .terraform
# uncomment the backend "s3" block in versions.tf, as in step 5, then:
terraform init \
  -backend-config=bucket=b4hub-$ENV-tfstate \
  -backend-config=key=bootstrap.tfstate \
  -backend-config=region=us-east-2 \
  -backend-config=kms_key_id=<state_kms_key_arn> \
  -backend-config=encrypt=true
terraform plan -var environment=$ENV      # only the deploy role's policy should change
terraform apply -var environment=$ENV
git checkout -- versions.tf
```

The same pattern (a partial `backend "s3" { use_lockfile = true }` plus the five `-backend-config` values per environment, with `key` set per root) is what `envs/test` and `envs/prod` use.

### Boundary rules for later roots

Every IAM role a root creates through the infra role must set `permissions_boundary` to `b4hub-<env>-boundary`: the boundary denies `iam:CreateRole` and `iam:PutRolePermissionsBoundary` for any other value.

### Who can assume what

| Role | Trusted subject | Permissions |
| --- | --- | --- |
| `b4hub-<env>-plan` | `repo:cacheplane@269322961/b4app@1440075505:*` (any ref) | `ReadOnlyAccess`, read state, lock object write |
| `b4hub-<env>-infra` | test: `ref:refs/heads/main`; prod: `environment:production` | `AdministratorAccess` capped by `b4hub-<env>-boundary` (no IAM users, access keys, login profiles, Organizations, or account actions; cannot edit the three roles or the boundary) |
| `b4hub-<env>-deploy` | same as infra | ECS rollout in cluster `b4hub-<env>`, `iam:PassRole` for the two task roles, push and pull on ECR repository `b4hub`, read `/b4hub/<env>/*` logs, `secretsmanager:DescribeSecret` on `b4hub/*` (ARNs only, never values), `ec2:DescribeSecurityGroups` (to find `b4hub-<env>-admin` for the migration task). An account bootstrapped before the last two were added needs bootstrap re-applied before its first deploy. |

Subjects use GitHub's immutable format, `repo:<owner>@<owner id>/<name>@<repository id>:<ref or environment>`, which this repository's tokens carry (`gh api repos/cacheplane/b4app/actions/oidc/customization/sub` reports `use_immutable_subject: true`); the ids are the `github_owner_id` and `github_repository_id` variables of `bootstrap/`. A trust policy written with the plain `repo:cacheplane/b4app:` prefix fails with `Not authorized to perform sts:AssumeRoleWithWebIdentity`.

## Environment roots

Each root declares two AWS providers (`aws` in `us-east-2`, and `aws.copy` for the cross-region backup copy: `us-west-2` for prod, the same region for test, which sets no copy region), calls `modules/hub`, and re-exports the outputs the owner needs (`alb_dns_name`, `acm_validation_records`, `db_master_secret_arn`, `secret_arns`, `cluster_name`, `service_name`, `ecr_repository_url`).

| Setting | test | prod |
| --- | --- | --- |
| `hostname` | `hub.test.b4.run` | `hub.b4.run` |
| `db_backup_retention_days` | 7 | 14 |
| `backup_copy_region` | none | `us-west-2` |
| `log_retention_days` | 30 (module default) | 90 |
| `monthly_budget_usd` | 70 | 80 |
| `desired_count` | 1 | 2 |
| `scheduled_backups_enabled` | true | true |

Test runs one task with rolling deployments. To restore two steady tasks,
set test `desired_count` to 2 and run
`aws ecs update-service --profile b4hub-test --region us-east-2 --cluster b4hub-test --service b4hub-test-hub --desired-count 2`.
Terraform ignores changes to the live service count.

These are Terraform targets. Production needs a reviewed apply, a database
maintenance window and the [recovery checks](#production-recovery-before-a-hub-release).
Merging alone does not establish the live values. The AWS Backup rule runs
daily at 06:00 UTC with 35-day expiry for the original and for the production
copy. RDS automatic backups use a separate window at 05:00–06:00 UTC.

The one required input is `alarm_email`, with no default. CI passes it as `TF_VAR_alarm_email` from the repository variable `B4HUB_ALARM_EMAIL`; by hand, `export TF_VAR_alarm_email=you@example.com`. AWS emails a subscription confirmation to it once per environment; the alarms stay silent until it is confirmed.

### Initialize a root by hand

The `-backend-config` values are the same five as for bootstrap, with `key=hub.tfstate` (`kms_key_id` is the key ARN, never an alias or bare id):

```bash
export ENV=test                            # prod: ENV=prod
export AWS_PROFILE=b4hub-$ENV
cd Infra/envs/$ENV
terraform init \
  -backend-config=bucket=b4hub-$ENV-tfstate \
  -backend-config=key=hub.tfstate \
  -backend-config=region=us-east-2 \
  -backend-config=kms_key_id=<state_kms_key_arn from bootstrap> \
  -backend-config=encrypt=true
```

### Owner steps before the first plan

1. Bootstrap both accounts (runbook above).
2. Add repository variables for each environment: `AWS_ROLE_PLAN_<ENV>`, `AWS_ROLE_INFRA_<ENV>`, `AWS_ROLE_DEPLOY_<ENV>`, `TFSTATE_KMS_KEY_ARN_<ENV>` (`TEST` and `PROD`), plus `B4HUB_ALARM_EMAIL`.
3. Create one GitHub Environment, `production` (required reviewer: the owner; deployment branches and tags: `main` and `hub-v*`). Do not create one for test: a job that declares `environment: test` presents the OIDC subject `environment:test`, which the test infra role does not trust (it trusts `ref:refs/heads/main`), so `apply-test` declares none. Prod trusts `environment:production`, which is also what gates it on the reviewer.
4. Make the GHCR package `ghcr.io/cacheplane/b4hub` public.

### First apply and DNS

The first apply of each root waits on certificate validation (up to 60 minutes; the apply jobs allow 90). The validation CNAMEs must already exist at Vercel before the first prod apply is approved, otherwise that apply sits waiting; the same goes for the first test apply. Read the records first with `terraform apply -target=module.hub.aws_acm_certificate.hub` (it needs the root's `-var alarm_email=...` or `TF_VAR_alarm_email`), add the `acm_validation_records` CNAMEs and a CNAME from the hostname to `alb_dns_name` at Vercel, then run the full apply (locally, or by merging).


**CAA.** Vercel publishes default CAA records on `b4.run` that allow only Let's Encrypt, Sectigo, and Google (`dig CAA b4.run`), so ACM can never issue for a name under it until Amazon's CAs are allowed. The Amazon issuers go on the apex, beside the three Vercel needs (once any explicit CAA record exists, the defaults no longer apply, so all seven are listed): a hub hostname is a CNAME, and a CNAME cannot share its name with a CAA record, so the CAA set the hub names inherit is the apex one. The records and the validation CNAMEs are managed with the Vercel CLI in the `cacheplane` team (`vercel dns add b4.run <name> <type> <value> --scope cacheplane`; the apex name is `''`), which is what the owner did on 2026-11-02:

```bash
for ca in letsencrypt.org sectigo.com pki.goog amazon.com amazontrust.com awstrust.com amazonaws.com; do
  vercel dns add b4.run '' CAA "0 issue \"$ca\"" --scope cacheplane
done
# one validation CNAME per environment from acm_validation_records (name relative to b4.run):
vercel dns add b4.run _<hash>.hub.test CNAME _<hash>.<id>.acm-validations.aws. --scope cacheplane
# after the root's full apply, the hostname itself:
vercel dns add b4.run hub.test CNAME <alb_dns_name>. --scope cacheplane
```

By hand, the targeted certificate apply runs in the root with `AWS_PROFILE=b4hub-$ENV` and `TF_VAR_alarm_email` set; it leaves the certificate in the state, which the full apply then validates.
### First deploy: flip `desired_count`

Both roots are created with `desired_count = 0`, since no image has been deployed. After the first deploy (the deploy workflow, Task 10) rolls the service out and `/readyz` is healthy, edit `desired_count = 0` to `1` in `envs/<env>/main.tf` and merge. That apply also creates the `RunningTaskCount` alarm, which only exists while `desired_count > 0`.

### CI and reading a plan comment

`infra.yml` ignores changes to this README, and on `main` it asks for the `production` approval only when a plan with the read-only role shows changes (the `Plan prod (main)` job); a merge that changes nothing in production ends without an approval request.

Until an account is bootstrapped and its `AWS_ROLE_*` and `TFSTATE_KMS_KEY_ARN_*` repository variables exist, the `plan` jobs run `fmt`, `validate`, and `tflint` only and print a notice, and the `apply` jobs skip with a warning, so a pull request is not red merely because AWS is not set up yet. Once the variables exist the same jobs plan and apply for real.

`.github/workflows/infra.yml` runs on pull requests that touch `Infra/`: a `test` job (format check and `terraform test` in the module) and a `plan` job per environment (format, validate, tflint, `terraform plan`). Each plan leg posts one comment, `Terraform plan: test` or `Terraform plan: prod`, updated in place on later pushes. Read the summary line first (`N to add, N to change, N to destroy`), then the resource list: any database, KMS key, or state bucket marked `delete` (a replacement shows as `delete + create`) means stop and ask. The comment holds only counts and resource addresses, because the repository is public; the full plan is in the plan step of the workflow run log. On a merge to `main`, `apply-test` runs, then `apply-prod` waits for the `production` reviewer. The approver sees the PR plan comment and the test apply that already ran; the prod job then re-plans and applies its own `plan.bin` in one job, so check the prod job log if the PR comment is old.

### Alarm notifications

Seven CloudWatch alarms (5xx, unhealthy hosts, p99 latency, running tasks, database free storage, CPU, connections; unhealthy hosts and running tasks exist only while `desired_count > 0`), an EventBridge rule that emails whenever a migrate task stops (the email shows the stop code and container exit code, so a clean run is also one email; it cannot filter on a non-zero exit), two EventBridge rules that email when an AWS Backup backup job fails, is aborted, or expires unstarted and when a copy job fails, and a monthly cost budget that emails at 150 percent of actual spend all go to `alarm_email` through the `b4hub-<env>-alerts` topic.

## Operator runbooks

Each is a numbered sequence you can repeat. Runbook 1 is the [bootstrap runbook](#bootstrap-runbook) above. Commands use `ENV` (`test` or `prod`) and the owner's `b4hub-<env>` profile (runbook step 2); nothing here runs from CI except the deploy workflow. **No step puts a secret on a command line or in a committed file:** values go through shell variables (builtins are not visible in `ps`), mode-0600 temp files that are wiped afterwards, or the terminal's own prompt.

Wipe a temp file with `rm -P <file>` on macOS or `shred -u <file>` on Linux; the examples name each file rather than a glob.

### 2. Bootstrap the database owner

Once per account, after the first `terraform apply` of the root and before the first deploy. It creates the role `b4hub_owner` and the database `b4hub` with the RDS master credential, which this step uses and nothing else does. Before the first deploy the admin task's `hub` container runs the placeholder image `ghcr.io/cacheplane/b4hub:main`, and Fargate stops a task whose image it cannot pull, so the GHCR package must already be public (owner step 4) or this task never reaches `RUNNING`.

1. **Give the two database secrets a throwaway value.** ECS refuses to start a task whose `valueFrom` secret has no value, and the `hub-admin` task references both URLs. Step 5 replaces these with the real URLs before any deploy:

   ```bash
   export ENV=test                            # prod: ENV=prod
   export AWS_PROFILE=b4hub-$ENV AWS_REGION=us-east-2
   aws login --profile cacheplane-mgmt   # only when the session has expired
   for s in database-admin-url database-url; do
     aws secretsmanager put-secret-value --secret-id b4hub/$s --secret-string placeholder > /dev/null
   done
   ```

2. **Generate both passwords** into shell variables of this terminal (hex is URL-safe; keep this terminal open until step 5), and copy the owner's to the clipboard:

   ```bash
   OWNER_PW=$(openssl rand -hex 24)
   APP_PW=$(openssl rand -hex 24)
   printf %s "$OWNER_PW" | pbcopy             # Linux: xclip -selection clipboard
   ```

3. **Open the psql shell** in a second terminal (same profile). It starts a `hub-admin` task, waits for it, and opens `/bin/sh` in the `psql` container, which already has `PGHOST`, `PGUSER=b4hub_master`, and `PGPASSWORD` from the RDS-managed secret. It needs the Session Manager plugin (`brew install --cask session-manager-plugin`) and stops the task when you exit:

   ```bash
   export ENV=test                            # same as the first terminal
   export AWS_PROFILE=b4hub-$ENV AWS_REGION=us-east-2
   cd <repository root>
   Infra/scripts/admin-shell.sh $ENV psql
   ```

4. **Run the bootstrap SQL.** The container has no copy of the repository, so paste the statements from `Infra/sql/bootstrap-owner.sql` at a psql prompt. The password is a psql variable, so it is never in a file or on a shell command line (psql's own history lives and dies with this task). In the shell:

   ```sh
   psql -v ON_ERROR_STOP=1
   ```

   then at the `postgres=>` prompt paste the owner password in place of `<clipboard>`, followed by the three statements exactly as they appear in the file:

   ```sql
   \set owner_password '<clipboard>'
   CREATE ROLE b4hub_owner WITH LOGIN CREATEROLE PASSWORD :'owner_password';
   -- PostgreSQL 16+ (createrole_self_grant is empty by default) gives the creator
   -- only ADMIN OPTION on a new role, and CREATE DATABASE ... OWNER needs SET ROLE.
   GRANT b4hub_owner TO CURRENT_USER;
   CREATE DATABASE b4hub OWNER b4hub_owner;
   \du b4hub_owner
   \l b4hub
   ```

   `\du` must list `b4hub_owner` with `Create role`, and `\l` must show `b4hub` owned by it. Then `\q` and `exit`; the task stops. Clear the clipboard (`printf '' | pbcopy`).

   psql takes the raw password. The generated hex passwords are the same raw and inside a URL, so this never matters for them; if you used your own password with URL-reserved characters, the URL in step 5 holds it percent-encoded, and the form pasted here must be the decoded one. Decode the clipboard in place, so the password never reaches a command line: `pbpaste | python3 -c 'import sys, urllib.parse; sys.stdout.write(urllib.parse.unquote(sys.stdin.read()))' | pbcopy`.

5. **Put the two real URLs in the secrets.** `b4hub_owner` is `DATABASE_ADMIN_URL`; `b4hub_app` does not exist yet: the first `b4hub migrate` creates it and sets its password from the `DATABASE_URL` you give here. Back in the first terminal:

   ```bash
   DB_HOST=$(aws rds describe-db-instances --db-instance-identifier b4hub-$ENV \
     --query 'DBInstances[0].Endpoint.Address' --output text)
   TLS='sslmode=verify-full&sslrootcert=/etc/ssl/certs/rds-global-bundle.pem'
   umask 077; tmp=$(mktemp -d)
   printf 'postgres://b4hub_owner:%s@%s:5432/b4hub?%s' "$OWNER_PW" "$DB_HOST" "$TLS" > "$tmp/admin"
   printf 'postgres://b4hub_app:%s@%s:5432/b4hub?%s'   "$APP_PW"   "$DB_HOST" "$TLS" > "$tmp/app"
   aws secretsmanager put-secret-value --secret-id b4hub/database-admin-url --secret-string file://$tmp/admin > /dev/null
   aws secretsmanager put-secret-value --secret-id b4hub/database-url       --secret-string file://$tmp/app   > /dev/null
   rm -P "$tmp/admin" "$tmp/app"; rmdir "$tmp"      # Linux: shred -u
   unset OWNER_PW APP_PW
   ```

   Never put the master password in either URL: it rotates under RDS's management.

### 3. Set the sign-in secrets

Do this before the first deploy. The sign-in hub is on `main` and `Infra/taskdefs/features.env` sets `INCLUDE_SIGNIN_SECRETS=1`, so the deploy adds these four secrets to the serving task (and `admin-shell.sh` to the admin task's `hub` container), and ECS will not start a task whose secret is empty.

1. `B4HUB_SECRET_KEY` (32 random bytes; it encrypts Apple refresh tokens at rest):

   ```bash
   umask 077; tmp=$(mktemp -d)
   openssl rand -base64 32 | tr -d '\n' > "$tmp/key"
   aws secretsmanager put-secret-value --secret-id b4hub/secret-key --secret-string file://$tmp/key > /dev/null
   rm -P "$tmp/key"
   ```

2. The three Apple values come from the Apple Developer portal, following the sign-in design's owner tasks: the Team ID (Membership details), and the Key ID and `.p8` private key of a key with Sign in with Apple enabled (Certificates, Identifiers & Profiles, Keys; the `.p8` downloads once). Keep the original at `~/.b4app/signing/AuthKey_<KeyID>.p8` with mode 600 (or in your password manager) so the second account can use it too; this step only ever copies it. The PEM goes in through `file://`, never pasted into a command:

   ```bash
   umask 077; tmp=$(mktemp -d)
   printf %s 'ABCDE12345' > "$tmp/team"      # your Team ID
   printf %s 'FGHIJ67890' > "$tmp/keyid"     # your Key ID
   cp ~/.b4app/signing/AuthKey_FGHIJ67890.p8 "$tmp/p8"
   aws secretsmanager put-secret-value --secret-id b4hub/apple-team-id     --secret-string file://$tmp/team  > /dev/null
   aws secretsmanager put-secret-value --secret-id b4hub/apple-key-id      --secret-string file://$tmp/keyid > /dev/null
   aws secretsmanager put-secret-value --secret-id b4hub/apple-private-key --secret-string file://$tmp/p8    > /dev/null
   rm -P "$tmp/team" "$tmp/keyid" "$tmp/p8"; rmdir "$tmp"      # the original stays in ~/.b4app/signing
   ```

3. Do both accounts (`ENV=test`, then `ENV=prod`; set `AWS_PROFILE=b4hub-$ENV` first). The Apple values are the same in both; `secret-key` is not: generate one per account.
4. Nothing else is needed here: the pull request that merged the sign-in hub set `INCLUDE_SIGNIN_SECRETS=1`, gave the Compose profile its `secret_key` file (`B4HUB_SECRET_KEY_FILE`, which `Hub/deploy/compose/test.sh` generates), and made the chart's kind install generate its key. Both task definitions already set `B4HUB_WEBAUTHN_RP_ID`.

### 3a. Set the APNs secrets

The hub sends push notifications through Apple when `B4HUB_PUSH_SENDER=apns`. The three secrets exist in Secrets Manager (`b4hub/apns-key-id`, `b4hub/apns-team-id`, `b4hub/apns-private-key`, created empty by `terraform apply`), but `Infra/taskdefs/features.env` ships `INCLUDE_APNS_SECRETS=0`, so no deploy references them yet and the hub runs with no push sender. ECS will not start a task whose secret is empty, so this is two steps: fill both accounts first, then flip the flag.

1. `terraform apply` each environment root (the secrets are new in the module), so the three empty secrets exist.
2. Put the values in. The Team ID is not secret but lives in Secrets Manager with the others; the key is the APNs `.p8` (team-scoped, Sandbox and Production) that you keep at `~/.b4app/signing/AuthKey_<key id>.p8` with mode 600. As in runbook 3 the PEM goes in through `file://`, never pasted into a command:

   ```bash
   umask 077; tmp=$(mktemp -d)
   printf %s 'GJJKL34HCT' > "$tmp/team"      # the Team ID
   printf %s '<key id>' > "$tmp/keyid"       # the APNs key's 10-character Key ID
   cp ~/.b4app/signing/AuthKey_<key id>.p8 "$tmp/p8"
   aws secretsmanager put-secret-value --secret-id b4hub/apns-team-id     --secret-string file://$tmp/team  > /dev/null
   aws secretsmanager put-secret-value --secret-id b4hub/apns-key-id      --secret-string file://$tmp/keyid > /dev/null
   aws secretsmanager put-secret-value --secret-id b4hub/apns-private-key --secret-string file://$tmp/p8    > /dev/null
   rm -P "$tmp/team" "$tmp/keyid" "$tmp/p8"; rmdir "$tmp"      # the original stays in ~/.b4app/signing
   ```

3. Do both accounts (`ENV=test`, then `ENV=prod`; set `AWS_PROFILE=b4hub-$ENV` first). The three values are the same in both: the APNs key is team-wide, and the hub picks sandbox or production per device token.
4. Check each account holds a value without printing it: `aws secretsmanager get-secret-value --secret-id b4hub/apns-key-id --query 'length(SecretString)'` (and the same for the other two) prints a number above 0; do not print the string.
5. Open a follow-up pull request that changes `INCLUDE_APNS_SECRETS=0` to `1` in `Infra/taskdefs/features.env` once both accounts hold values. The next deploy then adds the three secrets and `B4HUB_PUSH_SENDER=apns` to the serving task (not the migrate or admin tasks); the test deploy runs first, so watch it before production. If the hub fails to start, `serve` names the variable that is missing or malformed (never its value): fix the secret ([runbook 7](#7-set-or-rotate-a-secret)) and redeploy, or set the flag back to `0`.

### 4. First deploy

1. Runbooks 2 and 3 are done for `test`.
2. Merge to `main`. Watch `hub-image.yml` build and attest the image, which calls `hub-deploy.yml` for `test`:

   ```bash
   gh run watch "$(gh run list --workflow hub-image.yml --branch main --limit 1 --json databaseId --jq '.[0].databaseId')"
   gh run list --workflow hub-deploy.yml --limit 3
   ```

   The deploy job's log shows the migration task's last 200 lines; a failed migration stops the deploy before the service is touched.
3. The service still has `desired_count = 0`, so on this first deploy the migration runs and the new task definition is registered and set on the service, but there is no task to answer `/readyz`: the deploy skips that check and ends with a warning naming this step. Start the task by hand (Terraform ignores `desired_count` drift) and confirm:

   ```bash
   aws ecs update-service --cluster b4hub-test --service b4hub-test-hub --desired-count 1 > /dev/null
   aws ecs wait services-stable --cluster b4hub-test --services b4hub-test-hub
   curl -fsS https://hub.test.b4.run/readyz
   ```

4. Edit `desired_count = 0` to `1` in `envs/test/main.tf` and merge, so Terraform agrees. The service ignores `desired_count` drift by design (CI deploys and operators scale it, and a later apply must not roll that back), so this apply changes nothing on the service: it creates the `RunningTaskCount` and `UnHealthyHostCount` alarms, which only exist while `desired_count > 0`. Step 3's `update-service` is what starts the task.
5. Production: runbook 2 for `prod`, then the first `hub-v*` release (or a dispatch from `main`, [runbook 5](#5-deploy-a-given-digest-or-roll-back)) with the `production` reviewer's approval; repeat 3 and 4 with `b4hub-prod`, `hub.b4.run`, and `envs/prod/main.tf`.

### 5. Deploy a given digest, or roll back

The deploy workflow always runs the target digest's migrator before changing the service. Select a rollback digest that includes every applied migration and can serve the resulting schema. For example, after migration 0026, the 0025 migrator in `hub-v0.7.0` fails with `VersionMissing(26)` ([upgrade regression](../Hub/crates/b4hub-db/tests/migrate.rs)). Never delete ledger rows or reverse the migration to force a rollback.

If ECS rolls back a failed deployment automatically, verify the service's running revision, task digests, target health and readiness. Its previous tasks may keep serving without rerunning migrations. Hold devices that depend on 0026 until all serving tasks support it. If no compatible rollback image exists, qualify a forward fix.

1. **Find the digest.** Previously built images:

   ```bash
   gh api '/orgs/cacheplane/packages/container/b4hub/versions' --paginate \
     --jq '.[] | [.name, (.metadata.container.tags | join(",")), .created_at] | @tsv' | head -20
   ```

   What an environment runs right now is the service's current revision, not the family's latest: a deploy registers its revision before migrating, so a failed migration or a circuit-breaker rollback leaves a newer revision the service does not run. Read the service's revision, then its image (`<ecr>/b4hub@sha256:...`), and the revisions the family has had:

   ```bash
   RUNNING=$(aws ecs describe-services --cluster b4hub-$ENV --services b4hub-$ENV-hub \
     --query 'services[0].taskDefinition' --output text)
   aws ecs describe-task-definition --task-definition "$RUNNING" \
     --query "taskDefinition.containerDefinitions[?name=='hub'] | [0].image" --output text
   aws ecs list-task-definitions --family-prefix b4hub-$ENV-hub --sort DESC --max-items 20 \
     --query "taskDefinitionArns[?contains(@, ':task-definition/b4hub-$ENV-hub:')]" --output text
   aws ecs describe-task-definition --task-definition b4hub-$ENV-hub:<revision> \
     --query 'taskDefinition.containerDefinitions[0].image' --output text
   ```

2. **Dispatch.** Test deploys run from `main` only (the test deploy role trusts only that ref). Production runs from `main` or a `hub-v*` tag and waits for the `production` Environment's reviewer. Only a digest that `hub-image.yml` built and attested from `refs/heads/main` passes the attestation check.

   ```bash
   gh workflow run hub-deploy.yml --ref main -f environment=test -f digest=sha256:<64 hex>
   gh workflow run hub-deploy.yml --ref main -f environment=production -f digest=sha256:<64 hex>
   ```

3. Approve the production deployment (Actions, the run, Review deployments). The concurrency group is per environment and never cancels a running deploy; while one runs or waits for approval, a newer dispatch queues behind it, and a newer pending deploy **replaces** an older pending one, so only the latest queued digest runs. To roll back while a bad deploy is still waiting for approval, reject that one, then dispatch the old digest.
4. Confirm `curl -fsS https://hub.b4.run/readyz` (`hub.test.b4.run` for test), and read the deploy log for the migration output.

A push to `main` that changes only a task-definition template or the deploy scripts (`Infra/taskdefs/**`, `deploy.sh`, `render-taskdef.sh`, `run-migrate.sh`, `hub-deploy.yml`) also runs `hub-image.yml`, so it reaches `test` without a hub change: the image is rebuilt from the unchanged hub source at that commit and deployed with the new templates. Production picks the templates up on its next deploy.

### 6. Enroll a device before sign-in is live

For operator enrollment, run `b4hub enroll` in the admin task's `hub` container. It runs `/bin/sleep infinity` to keep ECS Exec available without starting a server or registering in `hub_instances`. This lets the owner CLI check for a fully drained service during protocol maintenance. Before raising the minimum, confirm the target environment, drain the serving tasks and allow their registrations to clear. Never remove registrations by hand. Restore the original service count even if the command fails, then verify readiness and the minimum. ECS Exec needs a writable root in this temporary container. The serving and migration tasks retain read-only roots. `admin-shell.sh` registers a new admin revision pinned to the ECR digest the service runs, so `b4hub` here is the deployed hub. Before the first deploy it falls back to Terraform's placeholder (`ghcr.io/cacheplane/b4hub:main`, which needs the package to be public) and warns.

1. Open the shell:

   ```bash
   export ENV=test AWS_PROFILE=b4hub-test AWS_REGION=us-east-2
   Infra/scripts/admin-shell.sh $ENV hub
   ```

2. First org and user, once (the values are yours):

   ```sh
   b4hub seed --org acme --org-name "Acme" --user brian --name "Brian" --email brian@example.com
   ```

3. Print a code and read it **from this terminal only**; it never goes into logs, chat, or a ticket:

   ```sh
   b4hub enroll --user brian
   ```

   (`--org <slug>` when more than one org exists.) Enter it on the Mac with `agent-workspace hub join` and the hub's URL, within the code's lifetime. A Mac is joined to one hub at a time: if it is on another hub (the test hub, a Compose hub), run `agent-workspace hub leave` there first, which revokes that device and leaves its uploaded history in place.
4. `exit`. The script stops the task.

### 7. Set or rotate a secret

1. Write the new value from a mode-0600 temp file, never the command line:

   ```bash
   umask 077; tmp=$(mktemp -d)
   # put the new value in $tmp/value (generated, or saved from your editor)
   aws secretsmanager put-secret-value --secret-id b4hub/<name> --secret-string file://$tmp/value > /dev/null
   rm -P "$tmp/value"; rmdir "$tmp"
   ```

   `<name>` is one of `database-admin-url`, `database-url`, `secret-key`, `apple-team-id`, `apple-key-id`, `apple-private-key`, `apns-key-id`, `apns-team-id`, `apns-private-key`.
2. Tasks read secrets at start, so roll the service:

   ```bash
   aws ecs update-service --cluster b4hub-$ENV --service b4hub-$ENV-hub --force-new-deployment > /dev/null
   aws ecs wait services-stable --cluster b4hub-$ENV --services b4hub-$ENV-hub
   ```

   then `curl -fsS https://hub.b4.run/readyz` (`hub.test.b4.run` for test).
3. Per secret: a changed `database-url` password also needs the role's password changed, which `b4hub migrate` does from that URL, so dispatch a deploy of the current digest ([runbook 5](#5-deploy-a-given-digest-or-roll-back)) instead of only forcing a rollout. **`b4hub/secret-key` cannot be rotated** until the hub gains a re-encrypt command: it encrypts stored Apple refresh tokens, and a new key makes them unreadable. Apple's key is rotated in the developer portal: create the new key, set `apple-key-id` and `apple-private-key`, roll, then revoke the old one.

### Production recovery before a Hub release

1. **Check the plan before approval.** Confirm the commit and production
   account. Retire obsolete approvals without applying them. Review the
   current plan again if the base, environment or drift changed. For the
   recovery rollout the only expected differences are adding the database
   selection, updating retention in place from 0 to 14 days and replacing
   the admin task definition if still on the serving template. Stop on
   changes to the service, database identity, deletion protection, keys,
   vaults, or unrelated settings. In particular never replace a copy vault
   as part of this change.
2. **Reserve the outage.** Confirm an available encrypted pre-change snapshot
   and no unrelated pending modifications. If necessary take and verify a
   fresh on-demand point first. [Crossing zero interrupts service](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_WorkingWithAutomatedBackups.BackupRetention.html).
   The root keeps `apply_immediately = false`. Confirm the live maintenance
   window (normally Sunday 09:00–10:00 UTC) before authorizing the current
   production apply. Check pending and actual retention afterward. Never
   force all pending changes just to accelerate recovery.
3. **Verify operator access.** Inspect the active `b4hub-prod-hub-admin`
   definition. Require the Hub entry point `/bin/sleep` with `infinity`
   and the PostgreSQL client command `sleep infinity`. Use the checked
   `admin-shell.sh` from this revision for operator work. Verify no extra
   serving instance registers and no administrative task remains afterward.
   Confirm both serving tasks, target health, relay, readiness and
   minimum protocol 2 (production's since 2026-12-21,
   [record](../docs/verification/2026-12-21-production-hub-protocol.md)) before continuing.
4. **Verify scheduled recovery.** With Python 3 and boto3 in an authenticated
   operator environment, run `python3 Infra/scripts/hub_recovery.py prod YYYY-MM-DD`
   for the completed UTC schedule date. Use `test` for the test account.
   The command uses the named B4 profile and reads only metadata. It checks
   the assignment, actual plan and rule IDs, available encrypted RDS snapshot
   and matching regional copy in production. It also checks live RDS retention
   and a nonempty restore window. The point must be under 36 hours old.
   The script holds if the latest restorable time trails the clock by over
   15 minutes. This is an operator check, not a guaranteed recovery objective.
   A missing or failed check holds the release. Investigate the relevant
   backup job, copy job or RDS events and rerun after remediation.
5. **Verify restoration.** After separate authorization, use a unique
   private temporary target for the point-in-time drill below with the
   production profile, source and network. Also perform B.1–3 on the
   verified regional copy. Keep service endpoints and secrets unchanged.
   For both comparisons verify the source and scratch resource IDs, network,
   encryption and distinct endpoints. In the non-serving PostgreSQL container
   set `SCRATCH` to the restored host, keep `PGHOST` on the source, and run
   the contents of [compare-recovery.sh](scripts/compare-recovery.sh) with
   Bash and argument `prod-before-0026` (or `prod-after-0026` once both
   databases include the migration). Use `test` for the test floor of 2.
   Supply the script on standard input or through a temporary client task
   definition. Keep credentials in the existing secret references. The check
   sets a read-only transaction and owner role, compares the migration
   ledger and protocol floor, then checks the tenant set and ordered changes
   through the restored maximum per tenant. A tenant created during the drill
   or a concurrent prune can invalidate the comparison. Reconcile differences
   and repeat on a quiet window. Keep only aggregate counts and timing.
6. **Close the gate.** Stop the comparison client. Remove only matched
   drill resources, including the return snapshot, and verify cleanup.
   Recheck the source and both production instances. Record the scheduled
   recovery point and copy, restore times, comparison and cleanup. If any
   check fails, preserve source recovery points and hold the release. Do
   not undo retention by crossing zero again. The [Hub release and migration](#5-deploy-a-given-digest-or-roll-back)
   still require their own approval and a compatible rollback plan.

### 8. Restore drill (monthly)

Prove a backup restores and holds the data. Two parts: a full drill in the test account from its own backups, and a restorability check of production's cross-region copy. Record the date in a `docs/verification/` record.

**Isolated test drill.** For a data recovery check, use A.1–2 with a unique,
unused test identifier. Verify the point belongs to the test database and is
complete and encrypted. Verify the restored instance is private, encrypted
and separate from the source. Skip the shared-service cutover in A.3–4 and
its reversal. Use a non-serving PostgreSQL client in the test VPC for the
read-only comparison in A.5. Assume the owner role inside each transaction,
set the tenant context explicitly and compare ordered changes through each
restored maximum sequence as in B.3. Keep rows, credentials and tenant IDs
out of the record. Verify the migration ledger, stop the client, delete only
the identified scratch instance and confirm removal and test readiness.
Report application cutover separately if an explicitly scheduled full drill
is required. Production remains outside the isolated drill.

**Isolated point-in-time drill.** In the test profile, read the source
instance and its automated backups by resource ID. Require active,
encrypted backups and a nonempty restore window. Pick an explicit UTC
time strictly inside that window, after the first snapshot. Record the
chosen time and how far the latest restorable time trails the clock.
Use `aws rds restore-db-instance-to-point-in-time` with that time, the
source identifier, a unique unused target identifier, the source subnet
group and database security group, `--no-publicly-accessible` and
`--no-multi-az`. Give the target a unique drill tag.
Verify the returned resource ID, tag, encryption key, network and distinct
endpoint before running the isolated comparison above. Record elapsed
time to availability and to successful comparison. Before deleting,
match the target's resource ID and tag again. Skip its final snapshot and
delete its automated backups. Confirm no temporary instance, snapshots,
retained backups, or comparison tasks remain. Check the source restore
window and Hub readiness again.

**A. Full drill in the test account** (the scratch instance is `b4hub-test-drill`, in the test VPC):

1. Pick the newest recovery point and prepare the restore metadata:

   ```bash
   export ENV=test AWS_PROFILE=b4hub-test AWS_REGION=us-east-2
   RP=$(aws backup list-recovery-points-by-backup-vault --backup-vault-name b4hub-test --by-resource-type RDS \
     --query 'sort_by(RecoveryPoints, &CreationDate)[-1].RecoveryPointArn' --output text)
   umask 077; tmp=$(mktemp -d)
   aws backup get-recovery-point-restore-metadata --backup-vault-name b4hub-test \
     --recovery-point-arn "$RP" --query RestoreMetadata > "$tmp/meta.json"
   # The metadata AWS returns is not restorable as is (seen 2026-11-04): it carries
   # DBSnapshotIdentifier, which start-restore-job refuses; Port 0; an IOPS value a
   # 20 GiB gp3 volume cannot take; and no security group, which would put the scratch
   # instance in the VPC's default group where the hub cannot reach it.
   SG=$(aws rds describe-db-instances --db-instance-identifier b4hub-$ENV \
     --query 'DBInstances[0].VpcSecurityGroups[0].VpcSecurityGroupId' --output text)
   # VpcSecurityGroupIds is a JSON array inside a string, as every metadata value is a string.
   jq --arg sg "[\"$SG\"]" '.DBInstanceIdentifier = "b4hub-test-drill" | .PubliclyAccessible = "false"
     | .Port = "5432" | .VpcSecurityGroupIds = $sg | del(.DBSnapshotIdentifier, .IOPS)' \
     "$tmp/meta.json" > "$tmp/drill.json"
   ```

2. Restore and wait (about 15 minutes):

   ```bash
   ROLE=$(aws iam get-role --role-name b4hub-test-backup --query Role.Arn --output text)
   JOB=$(aws backup start-restore-job --recovery-point-arn "$RP" --iam-role-arn "$ROLE" \
     --resource-type RDS --metadata file://$tmp/drill.json --query RestoreJobId --output text)
   # The instance exists only once AWS Backup has created it, so poll the job first (add --region in B).
   while :; do
     STATUS=$(aws backup describe-restore-job --restore-job-id "$JOB" --query Status --output text)
     case "$STATUS" in
       COMPLETED) break ;;
       ABORTED | FAILED) break ;;
     esac
     sleep 30
   done
   SCRATCH=""
   if [ "$STATUS" = COMPLETED ]; then       # nothing below runs unless the restore completed
     DRILL_ARN=$(aws backup describe-restore-job --restore-job-id "$JOB" --query CreatedResourceArn --output text)
     DRILL_ID=${DRILL_ARN##*:}                # the DB instance identifier
     aws rds wait db-instance-available --db-instance-identifier "$DRILL_ID"
     SCRATCH=$(aws rds describe-db-instances --db-instance-identifier "$DRILL_ID" \
       --query 'DBInstances[0].Endpoint.Address' --output text)
   else
     echo "restore job $JOB ended $STATUS; stop here:" >&2
     aws backup describe-restore-job --restore-job-id "$JOB" --query StatusMessage --output text
   fi
   echo "scratch host: ${SCRATCH:-none}"
   ```

   If `SCRATCH` is empty, stop and fix the cause (the next step refuses to run without it). Nothing here exits your shell.

3. **Point the test hub at it.** Never put secrets in task overrides; use the secrets, in the test account only. Save the two current URLs, then write the same URLs with the host swapped (the snapshot holds the same roles and passwords):

   ```bash
   LIVE=$(aws rds describe-db-instances --db-instance-identifier b4hub-test --query 'DBInstances[0].Endpoint.Address' --output text)
   if [ -n "$SCRATCH" ] && [ "$SCRATCH" != None ] && [ -n "$LIVE" ] && [ "$LIVE" != None ]; then
     for s in database-admin-url database-url; do
       aws secretsmanager get-secret-value --secret-id b4hub/$s --query SecretString --output text > "$tmp/$s.orig"
       sed "s/@$LIVE:/@$SCRATCH:/" "$tmp/$s.orig" > "$tmp/$s.drill"
     done
     # write only if both swapped URLs really point at the scratch host
     if grep -q "@$SCRATCH:" "$tmp/database-admin-url.drill" && grep -q "@$SCRATCH:" "$tmp/database-url.drill"; then
       for s in database-admin-url database-url; do
         aws secretsmanager put-secret-value --secret-id b4hub/$s --secret-string file://$tmp/$s.drill > /dev/null
       done
     else
       echo "the saved URLs do not contain the live host; nothing written; stop" >&2
     fi
   else
     echo "no scratch or live host; nothing written; stop" >&2
   fi
   ```

   The originals stay in `$tmp/*.orig` for step 6.

   The two `put-secret-value` calls are not atomic. If the second one fails, `database-admin-url` already points at the scratch host and `database-url` still at the live one: put both back from the saved originals before anything else (the same loop as step 6, which is safe to rerun), then start step 3 again:

   ```bash
   for s in database-admin-url database-url; do
     aws secretsmanager put-secret-value --secret-id b4hub/$s --secret-string file://$tmp/$s.orig > /dev/null
   done
   ```

   No deploy has run yet at this point, so the hub never used the half-written pair. The same holds in step 6: if a restore call fails, rerun the loop until both succeed before deleting anything.

4. Run the normal deploy of the digest test already runs ([runbook 5](#5-deploy-a-given-digest-or-roll-back)): it migrates and serves against the scratch instance. `curl -fsS https://hub.test.b4.run/readyz` must pass.
5. **Compare.** In `Infra/scripts/admin-shell.sh test psql` run the same query against both instances. The container's `PGHOST` is the live one; the scratch host is `$SCRATCH` from step 2. psql needs the `b4hub_owner` password, which is only on your laptop. The container's environment carries `PGPASSWORD` (the master password), which psql would send for any user and fail, so `unset PGPASSWORD` first (in the container shell, once); psql then prompts. Never print the password: copy it to the clipboard without showing it, paste at each prompt (the paste is not echoed), then clear the clipboard:

   ```bash
   # on the laptop, in the shell that holds $tmp
   sed -n -E 's#^postgres(ql)?://b4hub_owner:([^@]*)@.*#\2#p' "$tmp/database-admin-url.orig" | tr -d '\n' | pbcopy
   ```

   ```sh
   unset PGPASSWORD                          # else psql sends the master password
   # Run once with each host, saving both outputs. -W prompts before stdin is read.
   psql -X -W -h <live-or-scratch-host> -U b4hub_owner -d b4hub \
     -v ON_ERROR_STOP=1 -P pager=off <<'SQL'
   BEGIN READ ONLY;
   SELECT max(version) AS migration FROM _sqlx_migrations WHERE success;
   SELECT format('SET LOCAL b4hub.org_id = %L;
     SELECT current_setting(''b4hub.org_id'') AS org_id,
       count(*) AS changes, max(hub_seq) FROM changes;', id)
     FROM orgs ORDER BY id
   \gexec
   COMMIT;
   SQL
   ```

   Then `printf '' | pbcopy` (Linux: `xclip`).

   The password comes out of the URL as stored. A generated hex password needs no decoding; one with percent-escapes (`%40` and so on) must be decoded before it is pasted at the psql prompt, or psql rejects it: run the clipboard through the same `pbpaste | python3 ... unquote ... | pbcopy` pipe as in [runbook 2](#2-bootstrap-the-database-owner) step 4.

   The explicit tenant context matters: `changes` has forced row-level security, so an owner query without `b4hub.org_id` can report no rows even when data exists. Each restored `max(hub_seq)` must be less than or equal to the live one and the recovery point must be no older than the backup interval. Sequence numbers do not measure elapsed time. For a content comparison, hash the ordered change rows on the scratch instance and the live rows through the scratch instance's maximum sequence; compare those hashes as well as counts. Keep both queries in read-only transactions.
6. **Put the test account back**, then delete the scratch instance:

   ```bash
   for s in database-admin-url database-url; do
     aws secretsmanager put-secret-value --secret-id b4hub/$s --secret-string file://$tmp/$s.orig > /dev/null
   done
   # dispatch a deploy of the current digest again (runbook 5), then wait for that run to
   # finish and `curl -fsS https://hub.test.b4.run/readyz` to pass: the hub must be off the
   # scratch instance before it is deleted. Only then:
   aws rds delete-db-instance --db-instance-identifier "$DRILL_ID" --skip-final-snapshot --delete-automated-backups
   rm -P "$tmp/database-admin-url.orig" "$tmp/database-admin-url.drill" "$tmp/database-url.orig" "$tmp/database-url.drill"
   rm -f "$tmp/meta.json" "$tmp/drill.json"; rmdir "$tmp"
   ```

**B. Production's cross-region copy** restores in `us-west-2` (run with `AWS_PROFILE=b4hub-prod`):

The Organization's region policy allows `backup`, `backup-storage`, `kms`, `rds`, `ec2`, and `iam:PassRole` in `us-west-2` (added for the copy and this drill on 2026-11-02 and 2026-11-04); everything else stays denied there. The region has no RDS subnet group, so step 2 first creates `b4hub-prod-drill` from the default VPC's subnets (`aws rds create-db-subnet-group --region us-west-2 --db-subnet-group-name b4hub-prod-drill --subnet-ids <the four default-for-az subnets>`) and uses the default VPC's `default` security group; delete the subnet group with the instance.

1. `aws backup list-recovery-points-by-backup-vault --region us-west-2 --backup-vault-name b4hub-prod-copy --by-resource-type RDS --query 'sort_by(RecoveryPoints, &CreationDate)[-1].[RecoveryPointArn,CreationDate,Status]'`. The newest must be under 36 hours old and `COMPLETED`.
2. Restore it with `aws backup start-restore-job --region us-west-2 ...` as in A.2, with the metadata from `aws backup get-recovery-point-restore-metadata --region us-west-2 --backup-vault-name b4hub-prod-copy --recovery-point-arn <arn>`, `DBInstanceIdentifier` set to `b4hub-prod-drill`, the role `b4hub-prod-backup`, the same four metadata corrections as A.1 plus `del(.AvailabilityZone)` (the copied metadata names a source-region zone) and `.DeletionProtection = "false"` (production's metadata carries `true`, and a protected scratch instance refuses `delete-db-instance` until `modify-db-instance --no-deletion-protection`), `DBSubnetGroupName` set to `b4hub-prod-drill`, and `VpcSecurityGroupIds` to the default VPC's `default` group (the stack has no network in `us-west-2`). Poll the restore job and read `CreatedResourceArn` as in A.2 (every `aws` call with `--region us-west-2`), wait with `aws rds wait db-instance-available --region us-west-2 --db-instance-identifier "$DRILL_ID"`, then delete it with `aws rds delete-db-instance --region us-west-2 --db-instance-identifier "$DRILL_ID" --skip-final-snapshot`.
3. **Copy back and compare the data.** The copy vault uses its own customer managed key (`alias/b4hub-prod-copy` in `us-west-2`, PR #122), so its snapshot can be copied back under `alias/b4hub-prod-data` and restored into the hub's VPC. Run this after B.1, in the production account. Stop if any command fails; keep the resource identifiers for cleanup. The drill reads the live database through the admin task; production's database URLs and running service stay in place.

   ```bash
   export AWS_PROFILE=b4hub-prod AWS_REGION=us-east-2 AWS_PAGER=""
   RP=$(aws backup list-recovery-points-by-backup-vault --region us-west-2 \
     --backup-vault-name b4hub-prod-copy --by-resource-type RDS \
     --query 'sort_by(RecoveryPoints[?Status==`COMPLETED`], &CreationDate)[-1].RecoveryPointArn' --output text)
   # Confirm B.1's freshness requirement and that the snapshot uses the copy key.
   aws rds describe-db-snapshots --region us-west-2 --db-snapshot-identifier "$RP" \
     --query 'DBSnapshots[0].{Status:Status,Created:SnapshotCreateTime,Key:KmsKeyId}'
   aws kms describe-key --region us-west-2 --key-id alias/b4hub-prod-copy --query KeyMetadata.Arn
   STAMP=$(date -u +%Y%m%d%H%M%S)
   COPY_ID=b4hub-prod-drill-return-$STAMP
   DRILL_ID=b4hub-prod-drill-$STAMP
   aws rds copy-db-snapshot --source-region us-west-2 \
     --source-db-snapshot-identifier "$RP" --target-db-snapshot-identifier "$COPY_ID" \
     --kms-key-id alias/b4hub-prod-data --tags Key=Purpose,Value=restore-drill
   aws rds wait db-snapshot-available --db-snapshot-identifier "$COPY_ID"
   SUBNET=$(aws rds describe-db-instances --db-instance-identifier b4hub-prod \
     --query 'DBInstances[0].DBSubnetGroup.DBSubnetGroupName' --output text)
   SG=$(aws rds describe-db-instances --db-instance-identifier b4hub-prod \
     --query 'DBInstances[0].VpcSecurityGroups[0].VpcSecurityGroupId' --output text)
   aws rds restore-db-instance-from-db-snapshot --db-instance-identifier "$DRILL_ID" \
     --db-snapshot-identifier "$COPY_ID" --db-instance-class db.t4g.micro \
     --db-subnet-group-name "$SUBNET" --vpc-security-group-ids "$SG" \
     --no-publicly-accessible --no-multi-az --no-deletion-protection \
     --tags Key=Purpose,Value=restore-drill
   aws rds wait db-instance-available --db-instance-identifier "$DRILL_ID"
   SCRATCH=$(aws rds describe-db-instances --db-instance-identifier "$DRILL_ID" \
     --query 'DBInstances[0].Endpoint.Address' --output text)
   LIVE=$(aws rds describe-db-instances --db-instance-identifier b4hub-prod \
     --query 'DBInstances[0].Endpoint.Address' --output text)
   printf 'live: %s\nscratch: %s\n' "$LIVE" "$SCRATCH"
   ```

   In `Infra/scripts/admin-shell.sh prod psql`, run A.5's tenant-aware SQL against both hosts with `psql -X -h <host> -d b4hub -v ON_ERROR_STOP=1 -P pager=off`. This uses the container's live master credentials, which also work against the snapshot if that password has not rotated since the backup. Add `SET LOCAL ROLE b4hub_owner;` after `BEGIN READ ONLY;` to exercise the owner's access. If the master password rotated, use the stable `b4hub_owner` password through A.5's prompt procedure instead. Compare migration versions, per-org counts and maximum sequences. A stronger check hashes the ordered changes on the scratch instance and production through the restored maximum sequence for each org:

   ```sql
   BEGIN READ ONLY;
   SET LOCAL b4hub.org_id = '<org UUID>';
   SELECT count(*) AS changes, max(hub_seq),
     md5(coalesce(string_agg(md5(jsonb_build_array(org_id, hub_seq, device_id,
       device_seq, user_id, wall, "table", row_id, op, "column", value)::text),
       '' ORDER BY hub_seq), '')) AS digest
   FROM changes
   WHERE hub_seq <= <restored maximum sequence>;
   COMMIT;
   ```

   The bounded live count and digest must equal the restored count and digest. Save aggregate results only; no transcripts, credentials, or token rows belong in the verification record. After recording the comparison, exit the admin shell (which stops its task), then delete the scratch instance and the temporary return snapshot, keeping the recovery point in `b4hub-prod-copy`:

   ```bash
   aws rds delete-db-instance --db-instance-identifier "$DRILL_ID" \
     --skip-final-snapshot --delete-automated-backups
   aws rds wait db-instance-deleted --db-instance-identifier "$DRILL_ID"
   aws rds delete-db-snapshot --db-snapshot-identifier "$COPY_ID"
   curl -fsS https://hub.b4.run/readyz
   ```

   Record the recovery point, its age and encryption key, copy and restore identifiers, migration and per-org comparison results, cleanup, and production readiness. Monthly drills now include A, B.1–2, and B.3.

### 9. Incident basics

First look: `https://hub.<env>.b4.run/readyz` (`hub.b4.run` for prod), then the SNS alarm email and CloudWatch metrics/logs. External monitoring is deferred under [D-186](../docs/decisions/D-186-hosted-hub-followup-closeout.md); include its monitor in incident checks when that workstream resumes. Log groups are `/b4hub/<env>/hub` (serving), `/b4hub/<env>/migrate`, and `/b4hub/<env>/admin`.

| Alarm (`b4hub-<env>-...`) | Means | Check first |
| --- | --- | --- |
| `alb-5xx` | Five or more 5xx responses from the hub in five minutes | The hub log for `ERROR`; whether a deploy just ran |
| `unhealthy-hosts` | The target group has an unhealthy task for two minutes | `/readyz` (database or migrations not ready fails it) and the task's stopped reason in the ECS console |
| `latency-p99` | p99 of the hub's own request latency above 2 seconds for ten minutes (the `/v1/changes` long-poll and the WebSocket upgrade are excluded; the ALB's `TargetResponseTime` includes them and reads about 25 s by design) | The database CPU and connection alarms, then slow requests in the log |
| `running-tasks` | The service has no running task | `aws ecs describe-services` events; an image or secret that will not start; the circuit breaker may have rolled back |
| `rds-free-storage` | Under 2 GB free | Table sizes; the change log is pruned daily; storage autoscales to 100 GB |
| `rds-cpu` | CPU above 80 percent for fifteen minutes | RDS metrics; a runaway client in the hub log |
| `rds-connections` | More than 60 connections | A second hub process, a stuck migration task, or an admin task left running (stop it with the command `admin-shell.sh` printed) |

The EventBridge email `Migrate task ... stopped` arrives on every migrate run, clean or not; a non-zero exit code in it means a failed deploy (the workflow already stopped there). The monthly budget email means spend is over 150 percent of the budget. An AWS Backup email (`Backup Job State Change` or `Copy Job State Change`, raw event JSON) means that night has no recovery point, or none in the copy region: read `detail.statusMessage` in it, then `aws backup list-backup-jobs --by-state FAILED` (or `list-copy-jobs`), and start an on-demand backup once the cause is fixed. A backup that overlaps the RDS maintenance window fails this way (D-196).

Logs Insights, on `/b4hub/<env>/hub`:

```
fields @timestamp, @message
| filter level = "ERROR"
| sort @timestamp desc
| limit 50
```

Stop a runaway (the database is untouched; devices reconnect and resume from their cursors), then resume. The `running-tasks` alarm fires while it is stopped, since Terraform still says `desired_count = 1`:

```bash
aws ecs update-service --cluster b4hub-$ENV --service b4hub-$ENV-hub --desired-count 0
aws ecs update-service --cluster b4hub-$ENV --service b4hub-$ENV-hub --desired-count 1
```

Pause client writes without stopping anything (D-074): devices keep reading and `/readyz` stays green with `"maintenance": "read_only"`, while every API write (`POST /v1/enroll`, `POST /v1/changes`, `DELETE /v1/devices/self`) answers `503 maintenance` with `Retry-After: 30` and the Mac keeps its outbox; the hub's own `last_seen_at` touches and the daily prune continue. The `--message` text is public (an unauthenticated enroll caller sees it), so keep internal details out of it. Every instance notices within `B4HUB_MAINTENANCE_POLL_MS` (5 s). An instance that cannot read the database at start runs with maintenance off until it can (fail-open; it warns on every poll), which only matters if the database is reachable from some tasks and not others. Run it in the admin task's `hub` container (runbook 6; it has `DATABASE_ADMIN_URL`):

```bash
Infra/scripts/admin-shell.sh $ENV hub
```

```sh
b4hub maintenance status
b4hub maintenance on --message "restoring the database, back by 14:00 UTC"
b4hub maintenance off
```

On a Compose host the same commands run through the `migrate` service, which carries the admin URL: `docker compose run --rm migrate maintenance on --message "..."`, then `docker compose run --rm migrate maintenance off`. The switch is a row in `hub_settings`, so it survives deploys and restarts: `status` is the first thing to check when writes fail with `maintenance` and nobody remembers turning it on. Expect the `alb-5xx` alarm while it is on with an active Mac: the load balancer counts each refused write as a 5xx (the hub logs them at `WARN`, not `ERROR`), and the Mac client retries its outbox on its own schedule.

External monitoring remains deferred by the owner's 2026-11-05 closeout decision ([D-186](../docs/decisions/D-186-hosted-hub-followup-closeout.md)). CloudWatch alarms and confirmed SNS email subscriptions are operating in both accounts; external probes, paging/escalation, `status.b4.run`, and upstream status subscriptions are not claimed as configured. When the owner resumes that roadmap item, include both `/readyz` URLs, AWS Health for each account, `githubstatus.com`, and Apple's developer system status (`developer.apple.com/system-status`). Monthly restore drills and routine incident/runbook work continue.

### 10. The ALB was recreated

A new ALB has a new DNS name and, if the certificate was recreated, new validation records. Both live at Vercel, outside Terraform:

1. From the root, with the state backend initialized (see "Initialize a root by hand"): `terraform -chdir=Infra/envs/$ENV output -raw alb_dns_name` and `terraform -chdir=Infra/envs/$ENV output acm_validation_records`.
2. In the Vercel DNS for `b4.run`, re-point the CNAME `hub.test` (test) or `hub` (prod) at the new `alb_dns_name`, and re-add each validation CNAME from `acm_validation_records` (a certificate left unvalidated blocks the apply).
3. Wait for the certificate to be `ISSUED`, then `curl -fsS https://hub.<env>.b4.run/readyz`. Device sockets drop and resume from their cursors.

### 11. GHCR cleanup

`hub-ghcr-cleanup.yml` deletes old nightly and untagged images weekly, but only as a dry run until you opt in.

1. Run it once by hand as a dry run and read what it would delete:

   ```bash
   gh workflow run hub-ghcr-cleanup.yml -f dry-run=true
   gh run view "$(gh run list --workflow hub-ghcr-cleanup.yml --limit 1 --json databaseId --jq '.[0].databaseId')" --log
   ```

2. If the list is only what you expect (nothing tagged `latest`, `main`, `nightly`, or a release version, and no digest an environment runs), enable the scheduled sweep:

   ```bash
   gh variable set HUB_GHCR_CLEANUP_LIVE --body true
   ```

   `gh variable delete HUB_GHCR_CLEANUP_LIVE` returns it to dry runs.

### 12. Chart release

When publishing a `hub-v*` GitHub release, use `gh release create` with `--latest=false`. The [Mac installer](../docs/release.md#what-a-release-publishes) depends on the latest release having an `Agent-Workspace.zip` asset. Check the [download](https://github.com/cacheplane/b4app/releases/latest/download/Agent-Workspace.zip) still resolves to the production Mac tag afterwards.

Each `hub-v*` release also publishes the Helm chart whose version is in `Hub/chart/b4hub/Chart.yaml` (with `appVersion` set to the release's hub version) to GHCR as an OCI chart. The chart version is not derived from the tag: it is whatever `Chart.yaml` says at the release commit, and publishing the same chart version twice fails. Every release publishes the chart again with a new `appVersion`, so **every** release needs a chart version not yet published: bump `version` in `Hub/chart/b4hub/Chart.yaml` on `main` after each release (or before the next), whether or not anything under `Hub/chart/` changed. The release's first job checks this and fails before tagging or deploying anything when the version is already published (`hub-v0.4.0` hit it after its deploy, when the check ran only in the chart job).

A release is atomic: the image built from the release commit must be attested from `main`, then it gets the semver tags, then it deploys to production (with the `production` reviewer's approval), and only then is the chart published. A release cut from a `main` commit with no `sha-<sha>` image (a commit whose push did not touch `Hub/**` or the deploy files) fails in `promote`: dispatch `hub-image.yml` on `main` first (`gh workflow run hub-image.yml --ref main`; it builds `main`'s head, so do it while the release commit is still the head, and produces the `sha-` and `main` tags), then publish the release.

### 13. Run two tasks (prod)

The hub serves every link of one user on one instance (D-085), so production can run two tasks across two zones with rolling deploys and no outage.

1. Deploy a hub image that includes M8e Part B (migration `0008_instances`; `/readyz` reports `"relay"` and `"instances"`). An older image must not run beside two tasks: it has no claims and would serve any user's links.
2. In `envs/prod/main.tf` set `task_count = 2` and `desired_count = 2`, and `private_tasks = true` for the "next" tier's NAT (see `docs/deployment-architecture.md`, "Availability"). Merge, and let CI apply. `task_count > 1` switches the module to rolling deploys (minimum healthy 100 percent, maximum 200 percent) and turns on the target group's application-cookie stickiness on `b4hub-instance` (one hour). Terraform ignores `desired_count` drift on the running service, so also run `aws ecs update-service --cluster b4hub-prod --service b4hub-prod-hub --desired-count 2`.
3. Check both tasks: `aws elbv2 describe-target-health --target-group-arn <hub target group>` shows two healthy targets, and repeated `curl -sS -D - https://hub.b4.run/readyz` shows `"relay": "ok", "instances": "ok"` and a `Set-Cookie: b4hub-instance=` naming each instance in turn.
4. Every task writes a heartbeat every `B4HUB_HEARTBEAT_MS` (5 s; leave it unset so all tasks agree). A device whose user is served by the other task is answered `409 relocated` and retries at once; after its first link it carries the ALB's cookie and reconnects straight to its task.

What a rolling deploy looks like afterwards. ECS starts the new tasks first; each registers its instance, passes `/readyz`, and joins the target group. For each old task, in order:

1. The ALB deregisters it: no new connection reaches it, and its open links stay up for `deregistration_delay` (5 s with `task_count > 1`, set short on purpose; 60 s with one task).
2. When the delay ends the ALB cuts those links (the devices see the connection drop, with no close code). The task is still alive and heartbeating: on the test hub ECS sent SIGTERM about 16 s later (`docs/verification/2026-11-03-the-test-hub-on-two-tasks-live.md`). As each user's last link on it ends, the task releases that user's claim (D-172), so the devices' reconnects reach a new task and are claimed there at once. A device of one of its users that re-links during the 5 s is refused `409 relocated`, retries at once three times, then backs off (1 s, 2 s, ...).
3. On SIGTERM the hub fails `/readyz`, answers every command it was holding for an offline Mac `device_offline`, closes any link still open with 1001 (releasing each user's claim as their last link closes), and then deletes the claims left and its instance row.
4. The devices reconnect (their cookie names a deregistered target, so the ALB picks a live one), reach a new task, and are claimed there at once.

Nothing is down at any point: each device reconnects about once per deploy, as before, and resumes from its cursor. Before D-172 the old task kept its users' claims until SIGTERM, so reconnects were refused for those 16 s and devices were offline 17 to 35 s. A task that crashes instead of draining keeps its users for up to 20 s (four heartbeats), after which the next link of each user is claimed by a live task; until then those devices see `409 relocated` and back off.

### 14. Entitlements, usage, the storage ceiling and the recent window

The hub counts the bytes it stores for each user and can refuse a Mac's pushes once its user reaches a ceiling ([D-424](../docs/decisions/D-424-hub-entitlements-and-metering.md)). It can also limit an account's devices to its recent transcripts ([the recent window](#the-recent-window), [D-426](../docs/decisions/D-426-hub-recent-window.md)). **Until an entitlement is set, every account is unlimited and nothing is refused or withheld.** Setting defaults is an operator action on each hub, recorded in `docs/verification/`; it is never part of a deploy.

Every command below runs in the admin task's `hub` container:

```bash
Infra/scripts/admin-shell.sh $ENV hub
```

Say who you are once in that shell:

```sh
export B4HUB_OPERATOR=<your name>
```

The commands that change an assignment or a default (`entitlements assign`, `remove`, `defaults set` and `defaults clear`) refuse to run without it, or without `--operator <name>`, and record the change under that name ([the operator record](#the-operator-record)). Add `--json` to any command here to get one JSON document instead of text.

**Deploying migration 0027.** Deploy it in a quiet window, on the test hub first.

- It creates a trigger on each of the eleven synced tables and fills `user_usage` from their rows in one transaction, holding locks on them. The hub's reads and writes of those tables wait until it commits. How long that takes on a hosted hub's data has not been measured.
- It waits at most 10 seconds for each lock, so a long query on one of those tables fails the migration instead of stalling sync behind it. The deploy log then shows `canceling statement due to lock timeout`. It can also deadlock with a push in flight (`deadlock detected`). Either way it rolls back whole, the migrate task fails and the deploy stops before the service is touched. Nothing retries it: once the long query has ended, dispatch the deploy again ([runbook 5](#5-deploy-a-given-digest-or-roll-back)). If PostgreSQL ends the push in a deadlock instead, that request fails and the device retries it.
- Afterwards an image without 0027 cannot be deployed as a rollback (runbook 5).
- From then on every insert or update of a synced row also serialises the row to measure it, twice on an update. The cost on the hosted hubs has not been measured: after the deploy, watch the `rds-cpu` alarm's metric and `elapsed_ms` on the `POST /v1/changes` lines in the hub log.

**Read usage.**

```sh
b4hub usage top                              # the 20 users with the most stored bytes; --limit <n> for more
b4hub usage show --org <slug> --user <username>
```

`top` prints `<org> <username> <bytes>` per line, largest first. `show` prints `storedBytes <n>` and `recountedAt <time>` (or `never`).

**The live gate.** Pass it on a hub before setting any default there, on test first, and record it in `docs/verification/`.

1. Usage for a known account matches a recount. A test account given a ceiling below its usage is refused from its Mac and still works from a phone, and raising the assignment drains the Mac's queue.
2. That refusal, with a backlog of several megabytes on the Mac, goes through the load balancer: the Mac shows the notice, and the load balancer's 5xx count (`HTTPCode_ELB_5XX_Count`, which the `alb-5xx` alarm does not watch) stays flat. The hub answers before it has read the body, and that has only been proven in-process.
3. The migration's lock time. `SELECT execution_time / 1e9 FROM _sqlx_migrations WHERE version = 27` is the seconds the whole migration took, its waits for locks included, so the locks were held no longer than that.
4. `elapsed_ms` on the `POST /v1/changes` lines in the hub log, before and after the deploy.
5. How long one `b4hub usage recount --org <slug>` takes on the largest organisation.

**The hub's own pass leaves alone an organisation recounted in the last 12 hours** ([D-443](../docs/decisions/D-443-a-pass-spares-what-was-recounted-lately.md)), and likewise one whose recent window was recomputed in that time. Before this, every instance recounted every organisation when it started, holding each one's push lock while it did, so every deploy made every organisation's pushes wait once per instance. It has not been seen on a hosted hub with more than one instance.

**Set the defaults.** They apply to every account with no assignment of its own or its org's: `storage.retainedBytes`, `projects.count` and `projects.retainedBytes` from its next request, the two history keys when its window is next decided ([below](#the-recent-window)). Choose the storage and history limits from `usage top` on that hub (it does not list projects; `accounts show` prints one account's), on test first, then on production once the owner approves. The numbers in the design (30 days, 1 GiB served, 25 GiB retained) are placeholders; do not set them unmeasured.

```sh
b4hub entitlements defaults show
b4hub entitlements defaults set --key storage.retainedBytes --value <bytes>
b4hub entitlements defaults clear --key storage.retainedBytes
```

`show` prints `<key> <value> <source>` for each key, where the source is `default` or, with none set, `fallback`. `storage.retainedBytes` is the ceiling; `history.servedDays` and `history.servedBytes` are the recent window. Read [the recent window](#the-recent-window) before you set either. `projects.count` and `projects.retainedBytes` limit project backups; the project server enforces them, not the hub, and refuses with `409 project_quota` only a request that adds to a total and leaves it over its limit (`Preview/hub/API.md`, *Read account usage*). With nothing set they fall back to 32 and 134217728 (128 MiB), the other three to unlimited. The recounts below do not cover projects, which have [their own](../Preview/hub/README.md#stored-totals-and-the-recount).

**Deploy the hub before you assign a `projects.*` key or give it a default.** An instance from before these keys ignores them and logs an unknown-key warning each time it resolves an account that has one. Confirm that every serving task runs the new image first ([runbook 5](#5-deploy-a-given-digest-or-roll-back)).

Never edit the setting (`default_entitlements` in `hub_settings`) by hand. A malformed value is not read as unlimited: it is an error, so `GET /v1/me` and every Mac push answer 500 until it is fixed. On the project server, project saves, their plans, a pause that creates a project and the project usage read fail the same way. `defaults show` fails too, which is how to check. If one key's value is malformed, `defaults set` replaces it and `defaults clear` removes it. If the whole setting is not a JSON object, both refuse and leave it as it is, and no command repairs it: the row has to be corrected in SQL as the owner role.

**Change one account.**

```sh
b4hub entitlements show --org <slug> --user <username>
b4hub entitlements assign --org <slug> --user <username> --key storage.retainedBytes \
  --value <bytes> --expires-in-days 30 --note "<why>"
b4hub entitlements remove --org <slug> --user <username> --key storage.retainedBytes
```

- `show` prints what applies, with its source (`user`, `org`, `default` or `fallback`), then each stored assignment, or `no assignments`. An expired one is still listed, marked `expired`, and does not apply.
- **Without `--user`, `assign` and `remove` act on the whole organisation.** The most specific value wins, not the largest: a user's own assignment beats the org's, which beats the default, so an assignment can also lower one account.
- `assign` replaces the subject's assignment of that key whole. Leaving out `--expires-in-days` or `--note` clears the old one.
- For `assign` and `defaults set`, `--key` accepts only the five keys this build knows. `remove` and `defaults clear` accept any key, so one that a later build retired can be cleared; until it is, the hub logs a warning each time it resolves the account. When there was nothing to remove they change nothing, record nothing and say so: `no default was set for <key>`, or `no assignment of <key> for ...`. Then check the spelling.
- Only these commands write assignments. They connect as the owner role; the hub's serving role can read and delete them (deleting an account does), but not insert or update them.
- `--value` is `unlimited` or a whole number from 0 to 9223372036854775807. `--expires-in-days` is 1 to 36500; without it the assignment never expires. `--note` is trimmed and must not be empty. `show` prints it and the operator record keeps it for good, so keep secrets and email addresses out of it.

**A Mac was refused.** The hub logs this `WARN` line at most once per user per hour on each instance, however often the Mac retries:

```
fields @timestamp, org, user, device, stored_bytes, ceiling
| filter message = "refused a push at the storage ceiling"
| sort @timestamp desc
```

`org`, `user` and `device` are ids, not names. `stored_bytes` and `ceiling` are the numbers at the refusal. The client got `403 storage_ceiling` (`Hub/API.md`). Nothing was lost: the Mac keeps its unsent changes, says that the hub is not accepting more history, and keeps pulling, and the phone still works.

1. Find the account: `b4hub accounts find <user>`, with the whole id from the log line, prints its `<org>/<username>` ([runbook 15](#15-accounts-find-suspend-sign-out-delete)).
2. Decide whether the use is real. If the number looks wrong, recount the org first (below).
3. If it is, `entitlements assign` a larger `storage.retainedBytes`, or `unlimited`. Nothing else clears it: the hub never deletes synced rows to make room (D-089).
4. The Mac pushes its backlog by itself once its hold passes, up to an hour after its last refusal.

A Mac build that predates this does not know the error and retries every 30 seconds and after each local write. That is expected, and is why the hub refuses before reading the body.

**Recount.** Every instance passes over every organisation when it starts, so on every deploy, and then every 24 hours, and recounts those not recounted in the last 12 hours, by it, by another instance or by an operator. So a deploy within 12 hours of the last recount recounts nothing. To do it now, whatever the age:

```sh
b4hub usage recount --org <slug>             # every org without --org
```

It prints `corrected <org> <username> from <recorded> to <actual>` for each wrong number, then `<n> corrected`. An org that fails prints `failed <org>: <error>`, the others still run, and the command exits 1.

- A recount reads every synced row of the organisation while that organisation's pushes wait. The time on a large one has not been measured, so prefer `--org` and a quiet moment.
- Stored bytes can be wrong, even negative, between a write the hub did not count (a migration, or SQL by hand) and the next recount.
- The hub's own recount logs `corrected a user's stored bytes` at `WARN` for each correction, with `org`, `user`, `recorded` and `actual`, and `recounting stored bytes failed` at `ERROR` with `org` and `error`. In these two lines `org` is the slug, not the id. A correction nobody can explain by a migration or hand-written SQL means a write path is miscounting; investigate it. A failure can be an account deleted while it was being counted: that org is skipped until the next pass, so act only if it repeats.

On a Compose host the same commands run through the `migrate` service, as for maintenance mode: `docker compose run --rm migrate usage top`. For one that changes something, pass the name: `docker compose run --rm -e B4HUB_OPERATOR=<your name> migrate entitlements ...`.

#### The recent window

With `history.servedDays` or `history.servedBytes` set for an account, the hub serves its devices the transcripts of its pinned and recent threads only, and withholds the rest (`Hub/API.md`, *The recent window*). It deletes nothing: the threads stay listed, and the phone reads an older one from its Mac. No history entitlement is set on any hub. Set none on production until the owner says so.

**The order.** Deploy the hub, let the first recompute complete, update the Mac and the iPhone, and only then set a history entitlement. Nothing refuses an older build: there is no protocol raise for this. An older iPhone would show "No messages yet" for a withheld thread, and an older Mac cannot answer the phone's request for its history. The deploy alone withholds nothing. Before anyone but the owner has a device signed in to an account with a history entitlement, this has to be decided again (D-426).

**Deploying migration 0028.** What is said of 0027 above holds for it too: a quiet window, test first, 10 seconds at most for each lock, a failure rolls back whole, and an image without it cannot be deployed as a rollback. It locks `displayItems`, `orgs` and `users` against writes, not reads, while it builds an index on `displayItems`, and it measures no transcript. How long that takes on a hosted hub's data has not been measured.

**The first recompute fills the sizes, and a history limit is refused until it has.** The migration leaves `thread_window` empty. Each new instance fills it when it starts, one organisation at a time, holding that organisation's push lock while it reads its transcripts. Until then the hub does not know the threads' sizes and dates, so a limit would be applied wrongly. The commands check this (migration 0029), for a number given to `history.servedDays` or `history.servedBytes`:

- `entitlements assign` answers `` org <slug> has not been measured: run `b4hub window recompute --org <slug>` first ``.
- `entitlements defaults set` answers `` <n> orgs have not been measured: run `b4hub window recompute` first `` while any organisation is unmeasured (`1 org has not been measured` for one).

Both exit 1 and change nothing. `unlimited` and `storage.retainedBytes` are never refused this way. Every organisation that exists when 0029 is applied starts unmeasured, even if it was recomputed before. A recompute that completes marks it measured, whether you ran it or an instance did in its own pass. An organisation created later starts measured.

The first pass logs `corrected a thread's transcript bytes` once for every thread that has a transcript, with `recorded` 0; that is expected this once. To have it done now, run `b4hub window recompute` for every organisation after the deploy. If it exits 0 with no `failed` line, every organisation is measured. Lines that say `corrected ... from 0` mean that it did the filling itself.

**When a limit takes effect.** Setting, changing or removing an assignment or a default does not move the window by itself, and neither does an expiry. The window is decided in the user's next push, in the daily pass, or at once by:

```sh
b4hub window recompute --org <slug>          # every org without --org
```

- It recomputes each thread's numbers from the rows, decides again and prints `corrected <org> <username> <thread id> from <recorded> to <actual>` for each wrong transcript size, `changed <org> <username>: <n> now served, <n> now withheld` for each user with a change, then `<n> changed, <n> corrected`. An org that fails prints `failed <org>: <error>`, the others still run, and the command exits 1.
- It holds the organisation's push lock while it reads every transcript, as the recount does. The time on a large one has not been measured, so prefer `--org` and a quiet moment.
- The daily pass does the same after the recount, for every organisation on every instance, also when an instance starts, unless the organisation was recomputed in the last 12 hours. It is how a thread leaves the window by age, so one can be served for up to a day and a half past its limit: a pass that finds the last recompute under 12 hours old leaves it for its next one, a day later. It logs `corrected a thread's transcript bytes` at `WARN`, with `org` (the slug), `user`, `thread`, `recorded` and `actual`, and `recomputing the recent window failed` at `ERROR`. It does not log which threads changed.
- Neither wakes a device's open long-poll. A device that is polling sees the change at its next poll, 25 seconds later at most.

**See what an account is served.**

```sh
b4hub window show --org <slug> --user <username>
b4hub window show --org <slug> --user <username> --thread <thread id>
```

Without `--thread` it prints the two limits as `<key> <value> <source>`, then `threads served <n>`, `threads withheld <n>` (deleted threads included, also with no limit set, when the hub records them as served like every other thread) and `bytes served <n> of <limit>`. With `--thread` it prints one of:

| Answer | Meaning |
| --- | --- |
| `served` | Devices get its transcript. |
| `withheld: deleted` | The thread is deleted. With no limit set this is all that is printed: the hub records the thread as served, and no push or recompute will change that. |
| `withheld: outside the days` | It is not pinned and was last active before `history.servedDays`. |
| `withheld: does not fit the size` | What the threads before it left of `history.servedBytes` is too small for it. |
| `withheld` | It is withheld, but the rule would serve it now, so there is no reason to give. The second line below always follows. |

The first word is the state devices follow. When it and the rule disagree, because a limit, a pin or the time changed since the last decision, a second line says so: `out of date: now <served, or withheld and why>; the next push or recompute will change it`. When the thread is stored as served, the first line is then just `served`. Threads are named by id only. A thread the window has no row for is an error (`no thread <id> for user ...`).

**The live gate.** Not run on any hub. Run it on the test hub, then on production when the owner approves, before setting a history default there, and fill in [its record](../docs/verification/2026-12-30-hub-recent-window.md), which has the setup and the numbers to take. Use a test account with an updated Mac and iPhone.

1. A phone that holds every transcript, after the account gets a small window, ends holding only the window.
2. An older thread loads from the Mac, and with the Mac asleep shows the notice that says where its history is.
3. Sending in an older thread brings its transcript back to the phone.
4. Pinning an older thread that fits does the same.
5. Removing the assignment restores every transcript.
6. `elapsed_ms` on the `POST /v1/changes` lines during a streaming reply is not measurably worse than before the deploy.

The 30 days and 1 GiB in the design are placeholders. Measure on the hub first, then choose.

### 15. Accounts: find, suspend, sign out, delete

What an operator needs to do for an account, without a database shell ([D-429](../docs/decisions/D-429-hub-operator-cli.md)). Every command below runs in the admin task's `hub` container:

```bash
Infra/scripts/admin-shell.sh $ENV hub
```

Say who you are once in that shell:

```sh
export B4HUB_OPERATOR=<your name>
```

A command that changes an account refuses to run without a name (`name the operator with --operator <name> or B4HUB_OPERATOR`, exit status 2). It is at most 64 characters, and it is recorded as you type it: do not use an email address. The commands that only read need no name. Add `--json` to any command here to get one JSON document instead of text; errors still go to stderr, with the same exit status.

`suspend`, `resume`, `sign-out`, `devices revoke` and `delete` do not check [maintenance mode](#9-incident-basics): they work while it is on.

**Deploying migration 0029.** Deploy it in a quiet window, on the test hub first.

- It adds two empty columns to `users` and three to `orgs`, gives one of them a default for organisations created later, and creates the `operator_actions` table. It rewrites no row and builds no index on an existing table.
- It locks `orgs` and `users` completely until it commits: reads of them wait as well as writes, and most requests read them. It should be short, because nothing is rewritten, but how long it holds the locks on a hosted hub has not been measured.
- It waits at most 10 seconds for each lock. A failure rolls back whole and stops the deploy before the service is touched, as described for 0027 in [runbook 14](#14-entitlements-usage-the-storage-ceiling-and-the-recent-window).
- Afterwards an image without 0029 cannot be deployed as a rollback ([runbook 5](#5-deploy-a-given-digest-or-roll-back)).
- Every organisation then counts as unmeasured until its next recompute, so a history limit is refused until then ([the recent window](#the-recent-window)).

**Find an account, then read it.**

```sh
b4hub accounts find <text>
b4hub accounts show --org <slug> --user <username>
b4hub accounts list                          # the 50 newest; --org <slug> for one org, --limit <n> for more
```

- `<text>` is part of an email address (the account's own or the one Apple gave), a username, a display name, an org's slug or name, or a device's name, in any case. The whole id of a user, an org or a device works too.
- `find` and `list` print a line for each account, newest first: `<org>/<username>  <email>  <created>`, then `suspended` if it is, and for `find` what matched (`matched: device name`). An account that signed up in an app has no email of its own, so its Apple email is shown, or `-` with none.
- `find` prints at most 50 and `list` its `--limit`. When there were more, the last line says `showing the first <n>`. With no match they print `no accounts`.
- `show` prints the account and its ids, any suspension with its reason, the ways it signs in, its devices, its stored bytes, its projects and its entitlements. No command prints a token or a passkey.
- The projects line of `show` has three forms. `projects <count> · retainedBytes <bytes>` is the stored totals, zeros for an account with none. `projects not installed` means this database has no project server schema. `projects not readable by this role` means it has one, but the role you connected as may not use the schema or read its totals; the rest of the account still prints. With `--json`, `projects` is an object with `count` and `retainedBytes`, `null`, or `{"readable": false}`.
- `find`, and `list` without `--org`, read one organisation at a time, so they slow down as the number of organisations grows. That has not been measured.

**Suspend an account, and resume it.**

```sh
b4hub accounts suspend --org <slug> --user <username> --reason "<why>"
b4hub accounts show --org <slug> --user <username>       # suspended: since <time> (<why>)
b4hub accounts resume --org <slug> --user <username>
```

**Without `--user`, both act on the whole organisation.** An account is suspended while its user or its org is. Resuming a user in a suspended org leaves the account suspended, and resuming an org leaves suspended the users who were suspended on their own. The command says so on a second line (`org <slug> is still suspended`, or `<n> users in org <slug> are still suspended`, `1 user in org <slug> is still suspended` for one). Suspending a whole org prints `suspended org <slug> (<n> users)`, or `(1 user)`. Suspending again changes nothing, and the first reason stays.

**Before you rely on a suspension, confirm that every serving task runs an image that includes migration 0029.** A task on an older image does not know about suspensions and serves a suspended account in full. That can happen while a deploy is still rolling out, or after ECS rolls one back by itself ([runbook 5](#5-deploy-a-given-digest-or-roll-back), which also shows how to read the running image).

With `--json`, both print `changed`, `org`, `username` (null for a whole org) and `suspended`, which after a resume says whether the account, or the org, still is. For a user they add `orgSuspended`. For a whole org `suspend` adds `users`, how many it has, and `resume` adds `usersStillSuspended`. A value is null when it could not be read once the change was made; the text then leaves it out, and a warning goes to stderr.

- A suspension keeps all data. Nothing is deleted, nobody is signed out, and every token works again after the resume.
- While it lasts, the hub answers every authenticated request `403 account_suspended` (`Hub/API.md`, *A suspended account*). That includes deleting the account from the app; an operator still can.
- Open links are closed with close code 4004 and new ones are refused. The apps keep retrying, so they reconnect by themselves after a resume. If the signal to the instances is lost, a link closes at its own check, within a minute.
- A long-poll that was already waiting can still finish, up to about 25 seconds later.
- Signing in still succeeds, and so does redeeming an enrollment or pairing code minted earlier. The token they give is refused like the others.
- **What the person sees.** The Mac and iPhone apps have no screen for a suspended account yet. How they present the refusal has not been checked, so tell the person yourself.

**Sign an account out everywhere.**

```sh
b4hub accounts sign-out --org <slug> --user <username>   # signed <org>/<username> out of <n> sessions (1 session)
```

It ends every session, and the account's open links close. The devices stay registered and can sign in again. An unused pairing or enrollment code minted earlier still works until it expires. To keep a person out, suspend the account.

**Revoke one device.**

```sh
b4hub devices list --org <slug> --user <username>
b4hub devices revoke --org <slug> --device <device id>
```

`list` prints `<id>  <name>  <platform>  last seen <time, or never>`, then `revoked` for a revoked one. `revoke` does what the person's own removal of a device does: it ends the device's session, closes its link and withdraws the unused pairing codes it minted. The device must be enrolled again. What it uploaded stays. For a device that is already revoked it says so and changes nothing.

**Delete an account. This cannot be undone.**

```sh
b4hub accounts find <text>                               # be sure whose it is
b4hub accounts show --org <slug> --user <username>
b4hub accounts delete --org <slug> --user <username> --confirm <username>
```

`--confirm` must repeat the username, or nothing happens (`--confirm must repeat the username`). The command does what deleting the account in the app does:

1. It revokes the account's Apple sign-in tokens at Apple. If a token cannot be opened, or Apple cannot be reached or refuses, it stops with `could not delete <org>/<username>: <cause>` and exit status 1, and deletes nothing. When a stored token cannot be opened, none of the tokens found with it is revoked. When Apple refuses one, those before it may already be revoked; run the command again later.
2. It deletes the user, their sign-in methods and devices, their personal org and everything the hub stores for it, and prints `deleted <org>/<username>`.

- **Only the owner of a personal org can be deleted.** For an account in a shared org, which includes every one made with `b4hub seed`, it answers `could not delete <org>/<username>: the account belongs to a shared org` and changes nothing. Suspend it instead.
- It needs `B4HUB_SECRET_KEY` for any account, and the `B4HUB_APPLE_*` settings for one that holds an Apple token. The admin task has them while `INCLUDE_SIGNIN_SECRETS=1`. With none of the Apple settings such an account is not deleted, and the line ends with `Sign in with Apple is not configured on this hub`, even if only this shell lacks them. With some of them but not all, `accounts delete` stops for every account with a configuration error (exit status 2).
- A suspended account can be deleted.
- It has not been run against Apple's real service.

#### The operator record

```sh
b4hub operator log                           # the 50 newest changes; --limit <n> for more
b4hub operator log --org <slug> [--user <username>]
```

It prints `<time>  <operator>  <action>  <org>/<username>  <detail>` for each change, newest first, with only `<org>` for a change to a whole org and `-` for a change to the hub's defaults, or `no actions recorded`.

- **Recorded:** `accounts suspend`, `resume`, `sign-out` and `delete`; `devices revoke`; `entitlements assign`, `remove`, `defaults set` and `defaults clear`. One that finds nothing to change records nothing, except `sign-out`, which records `0` sessions.
- **Not recorded:** `maintenance`, `protocol`, `seed`, `enroll`, `prune`, `usage recount` and `window recompute`.
- The record is written after the change. If that fails the command prints `the change was made but could not be recorded: <action>` and exits 1. **The change stands.** Do not repeat the command to get a record; note the change in the incident or ticket instead.
- A record outlives its account, so `--org` and `--user` still find a deleted one by its old names.
- The hub never copies an account's email address into the record. It does keep the username, the org's slug and the name of a revoked device. What you type is kept as you type it: your name, a suspension's reason, an assignment's note. Keep email addresses and secrets out of them.

On a Compose host the same commands run through the `migrate` service: `docker compose run --rm -e B4HUB_OPERATOR=<your name> migrate accounts suspend ...`. That service has no `B4HUB_SECRET_KEY`, so `accounts delete` stops there with a configuration error until it is given the secret.

**The live gate.** Not run on any hub. [Its record](../docs/verification/2026-12-31-hub-operator-cli.md) has the steps. Run it with a throwaway account on the test hub first, then on production when the owner approves.
