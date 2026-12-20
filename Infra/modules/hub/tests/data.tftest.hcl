# Tests apply against a mocked AWS provider; nothing here needs credentials.
# The mock_provider blocks below are a copy of the canonical ones in
# network.tftest.hcl (test files cannot share mocks; see tests/README.md).
# Change that file first, then copy the change here.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111111111111"
    }
  }

  mock_data "aws_elb_service_account" {
    defaults = {
      arn = "arn:aws:iam::033677994240:root"
    }
  }

  mock_resource "aws_lb" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-2:111111111111:loadbalancer/app/b4hub-test/0123456789abcdef"
    }
  }

  mock_resource "aws_lb_target_group" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-2:111111111111:targetgroup/b4hub-test-hub/0123456789abcdef"
    }
  }

  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-2:111111111111:certificate/00000000-0000-0000-0000-000000000000"
    }
  }

  mock_resource "aws_wafv2_web_acl" {
    defaults = {
      arn = "arn:aws:wafv2:us-east-2:111111111111:regional/webacl/b4hub-test-web-acl/00000000-0000-0000-0000-000000000000"
    }
  }

  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:us-east-2:111111111111:key/00000000-0000-0000-0000-000000000000"
    }
  }

  mock_resource "aws_db_instance" {
    defaults = {
      arn = "arn:aws:rds:us-east-2:111111111111:db:b4hub-test"
      master_user_secret = [{
        secret_arn = "arn:aws:secretsmanager:us-east-2:111111111111:secret:rds!db-00000000-0000-0000-0000-000000000000-AbCdEf"
      }]
    }
  }

  mock_resource "aws_backup_vault" {
    defaults = {
      arn = "arn:aws:backup:us-east-2:111111111111:backup-vault:b4hub-test"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111111111111:role/b4hub-test-backup"
    }
  }

  mock_resource "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:us-east-2:111111111111:repository/b4hub"
      repository_url = "111111111111.dkr.ecr.us-east-2.amazonaws.com/b4hub"
    }
  }

  mock_resource "aws_ecs_cluster" {
    defaults = {
      arn = "arn:aws:ecs:us-east-2:111111111111:cluster/b4hub-test"
    }
  }

  mock_resource "aws_ecs_task_definition" {
    defaults = {
      arn = "arn:aws:ecs:us-east-2:111111111111:task-definition/b4hub-test-hub:1"
    }
  }

  mock_resource "aws_sns_topic" {
    defaults = {
      arn = "arn:aws:sns:us-east-2:111111111111:b4hub-test-alerts"
    }
  }

  mock_resource "aws_cloudwatch_event_rule" {
    defaults = {
      arn = "arn:aws:events:us-east-2:111111111111:rule/b4hub-test-migrate-stopped"
    }
  }
}

mock_provider "aws" {
  alias = "copy"

  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:us-west-2:111111111111:key/11111111-1111-1111-1111-111111111111"
    }
  }

  mock_resource "aws_backup_vault" {
    defaults = {
      arn = "arn:aws:backup:us-west-2:111111111111:backup-vault:b4hub-test-copy"
    }
  }
}

variables {
  environment        = "test"
  alarm_email        = "ops@example.com"
  monthly_budget_usd = 70
}

run "no_secret_values_in_terraform" {
  command = apply

  assert {
    condition     = length(aws_secretsmanager_secret.this) == 9
    error_message = "nine secrets exist"
  }

  assert {
    condition     = toset(keys(aws_secretsmanager_secret.this)) == toset(["database-admin-url", "database-url", "secret-key", "apple-team-id", "apple-key-id", "apple-private-key", "apns-key-id", "apns-team-id", "apns-private-key"])
    error_message = "secrets are keyed by short name"
  }

  assert {
    condition     = alltrue([for k, s in aws_secretsmanager_secret.this : s.name == "b4hub/${k}" && s.recovery_window_in_days == 7])
    error_message = "secret names are b4hub/<name> with a 7-day recovery window"
  }

  assert {
    condition     = alltrue([for k, s in aws_secretsmanager_secret.this : s.kms_key_id == aws_kms_key.this.arn])
    error_message = "every secret is encrypted with the account key"
  }

  # Values are set by the owner with the CLI. A version resource anywhere in
  # the module would put a value in state, so scan the module's own files.
  assert {
    condition     = length(regexall("resource\\s+\"aws_secretsmanager_secret_version\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 0
    error_message = "the module declares no aws_secretsmanager_secret_version"
  }
}

run "rds_private_encrypted" {
  command = apply

  assert {
    condition     = aws_db_instance.hub.publicly_accessible == false
    error_message = "the database is not public"
  }

  assert {
    condition     = aws_db_instance.hub.storage_encrypted == true && aws_db_instance.hub.kms_key_id == aws_kms_key.this.arn
    error_message = "storage is encrypted with the account key"
  }

  assert {
    condition     = aws_db_instance.hub.manage_master_user_password == true && aws_db_instance.hub.master_user_secret_kms_key_id == aws_kms_key.this.arn
    error_message = "RDS manages the master password under the account key"
  }

  assert {
    condition     = aws_db_instance.hub.engine == "postgres" && aws_db_instance.hub.engine_version == "17" && aws_db_instance.hub.auto_minor_version_upgrade == true
    error_message = "PostgreSQL 17 with automatic minor upgrades"
  }

  assert {
    condition     = aws_db_instance.hub.allocated_storage == 20 && aws_db_instance.hub.max_allocated_storage == 100 && aws_db_instance.hub.storage_type == "gp3"
    error_message = "gp3, 20 GiB growing to 100"
  }

  assert {
    condition     = aws_db_instance.hub.vpc_security_group_ids == toset([aws_security_group.db.id])
    error_message = "only the db security group is attached"
  }

  assert {
    condition     = aws_db_instance.hub.deletion_protection == false && aws_db_instance.hub.skip_final_snapshot == true
    error_message = "test environments are disposable"
  }

  assert {
    condition     = aws_kms_key.this.enable_key_rotation == true && aws_kms_key.this.deletion_window_in_days == 30
    error_message = "the account key rotates and has a 30-day deletion window"
  }
}

run "prod_deletion_protection" {
  command = apply

  variables {
    environment = "prod"
  }

  assert {
    condition     = aws_db_instance.hub.deletion_protection == true
    error_message = "prod is deletion protected"
  }

  assert {
    condition     = aws_db_instance.hub.skip_final_snapshot == false && aws_db_instance.hub.final_snapshot_identifier == "b4hub-prod-final"
    error_message = "prod takes a final snapshot"
  }
}

run "copy_action_only_with_region" {
  command = apply

  assert {
    condition     = length(one(aws_backup_plan.hub.rule).copy_action) == 0 && length(aws_backup_vault.copy) == 0
    error_message = "no copy action or copy vault by default"
  }

  assert {
    condition     = one(aws_backup_plan.hub.rule).schedule == "cron(0 6 * * ? *)" && one(one(aws_backup_plan.hub.rule).lifecycle).delete_after == 35
    error_message = "daily at 06:00 UTC, kept 35 days"
  }

  assert {
    condition     = length(aws_kms_key.copy) == 0 && length(aws_kms_alias.copy) == 0
    error_message = "no copy key without a copy region"
  }
}

run "copy_action_with_region" {
  command = apply

  variables {
    backup_copy_region = "us-west-2"
  }

  assert {
    condition     = length(one(aws_backup_plan.hub.rule).copy_action) == 1 && length(aws_backup_vault.copy) == 1
    error_message = "one copy action and a copy vault with a region"
  }

  assert {
    condition     = one(one(aws_backup_plan.hub.rule).copy_action).destination_vault_arn == "arn:aws:backup:us-west-2:111111111111:backup-vault:b4hub-test-copy"
    error_message = "copies land in the copy vault in the copy region"
  }

  assert {
    condition     = one(one(one(aws_backup_plan.hub.rule).copy_action).lifecycle).delete_after == 35
    error_message = "copies are kept 35 days"
  }

  assert {
    condition     = length(aws_kms_key.copy) == 1 && aws_backup_vault.copy[0].kms_key_arn == aws_kms_key.copy[0].arn && aws_kms_key.copy[0].enable_key_rotation && aws_kms_alias.copy[0].name == "alias/b4hub-test-copy"
    error_message = "the copy vault is encrypted with its own rotating customer managed key in the copy region"
  }

  assert {
    condition     = aws_backup_vault.copy[0].force_destroy
    error_message = "the copy vault may be replaced with recovery points in it (a key change replaces it)"
  }
}

run "backup_role_is_bounded" {
  command = apply

  assert {
    condition     = aws_iam_role.backup.permissions_boundary == "arn:aws:iam::111111111111:policy/b4hub-test-boundary"
    error_message = "the backup role carries the permissions boundary"
  }

  assert {
    condition     = jsondecode(aws_iam_role.backup.assume_role_policy).Statement[0].Principal.Service == "backup.amazonaws.com"
    error_message = "the role trusts AWS Backup"
  }

  assert {
    condition     = jsondecode(aws_iam_role.backup.assume_role_policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "111111111111"
    error_message = "the backup trust is limited to this account (confused deputy)"
  }

  assert {
    condition     = length(aws_backup_selection.hub[0].resources) == 1
    error_message = "the selection targets the database"
  }
}

run "daily_test_snapshots_without_point_in_time_recovery" {
  command = apply

  variables {
    db_backup_retention_days  = 0
    scheduled_backups_enabled = true
    backup_copy_region        = null
  }

  assert {
    condition     = length(aws_backup_selection.hub) == 1 && one(aws_backup_selection.hub[0].resources) == aws_db_instance.hub.arn && aws_backup_selection.hub[0].plan_id == aws_backup_plan.hub.id
    error_message = "the existing daily plan must cover only the test database"
  }

  assert {
    condition     = aws_db_instance.hub.backup_retention_period == 0 && length(one(aws_backup_plan.hub.rule).copy_action) == 0
    error_message = "test snapshots must leave RDS automatic retention and cross-region copies disabled"
  }
}

run "pause_scheduled_backups" {
  command = plan

  variables {
    scheduled_backups_enabled = false
    backup_copy_region        = "us-west-2"
  }

  assert {
    condition     = length(aws_backup_selection.hub) == 0 && length(aws_backup_vault.copy) == 1 && aws_db_instance.hub.backup_retention_period == var.db_backup_retention_days
    error_message = "pausing removes the database assignment while keeping the copy vault and RDS recovery window"
  }
}

run "test_recovery_window_and_daily_snapshots" {
  command = apply

  variables {
    db_backup_retention_days  = 7
    scheduled_backups_enabled = true
    backup_copy_region        = null
  }

  assert {
    condition     = aws_db_instance.hub.backup_retention_period == 7 && !aws_db_instance.hub.apply_immediately
    error_message = "keep seven days of test recovery without forcing a restart on every apply"
  }

  assert {
    condition     = aws_db_instance.hub.backup_window == "05:00-06:00" && one(aws_backup_plan.hub.rule).schedule == "cron(0 6 * * ? *)" && aws_db_instance.hub.maintenance_window == "sun:09:00-sun:10:00"
    error_message = "keep the automated backup, daily snapshot and Sunday maintenance windows separate"
  }

  assert {
    condition     = one(aws_backup_selection.hub[0].resources) == aws_db_instance.hub.arn && length(one(aws_backup_plan.hub.rule).copy_action) == 0
    error_message = "test retains the daily snapshot without a cross-region copy"
  }
}

run "production_recovery_keeps_deletion_protection" {
  command = apply

  variables {
    environment               = "prod"
    db_backup_retention_days  = 14
    scheduled_backups_enabled = true
    backup_copy_region        = "us-west-2"
  }

  assert {
    condition     = aws_db_instance.hub.backup_retention_period == 14 && !aws_db_instance.hub.apply_immediately && aws_db_instance.hub.deletion_protection && !aws_db_instance.hub.skip_final_snapshot
    error_message = "production enables two weeks of recovery at maintenance and keeps its deletion safeguards"
  }

  assert {
    condition     = aws_backup_selection.hub[0].plan_id == aws_backup_plan.hub.id && one(aws_backup_selection.hub[0].resources) == aws_db_instance.hub.arn && aws_backup_selection.hub[0].iam_role_arn == aws_iam_role.backup.arn
    error_message = "the plan selects only the production database using the bounded backup role"
  }

  assert {
    condition     = one(one(aws_backup_plan.hub.rule).copy_action).destination_vault_arn == aws_backup_vault.copy[0].arn && one(one(one(aws_backup_plan.hub.rule).copy_action).lifecycle).delete_after == 35
    error_message = "the production selection keeps the existing 35-day regional copy policy"
  }
}
