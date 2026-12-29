# Checks the plan against the project's promises. AWS is mocked: no account,
# no cost. Run with: terraform test
mock_provider "aws" {
  override_during = plan

  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-south-1a", "ap-south-1b", "ap-south-1c"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:ap-south-1:111122223333:mock" }
  }
  mock_resource "aws_db_instance" {
    defaults = { master_user_secret = [{ secret_arn = "arn:mock", secret_status = "active", kms_key_id = "mock" }] }
  }
  mock_resource "aws_security_group" {
    defaults = { id = "sg-mock" }
  }
}

variables {
  alert_email = "test@example.com"
}

run "database_is_private_and_encrypted" {
  command = plan

  assert {
    condition     = aws_db_instance.main.publicly_accessible == false
    error_message = "The database must not have a public address."
  }
  assert {
    condition     = length(aws_route_table.db.route) == 0
    error_message = "The database subnets must have no route out of the VPC."
  }
  assert {
    condition     = alltrue([for s in aws_subnet.db : s.map_public_ip_on_launch != true])
    error_message = "The database subnets must not hand out public addresses."
  }
  assert {
    condition = alltrue([for r in [
      aws_vpc_security_group_ingress_rule.db_from_relay,
      aws_vpc_security_group_ingress_rule.relay_from_db,
      aws_vpc_security_group_egress_rule.db_to_relay,
    ] : r.cidr_ipv4 == null && r.cidr_ipv6 == null && r.referenced_security_group_id != null])
    error_message = "Inbound rules, and everything on the database, must name a security group and not an address range."
  }
  assert {
    condition     = aws_db_instance.main.storage_encrypted
    error_message = "Storage must be encrypted."
  }
  assert {
    condition     = one([for p in aws_db_parameter_group.main.parameter : p.value if p.name == "rds.force_ssl"]) == "1"
    error_message = "Connections must need TLS."
  }
  assert {
    condition     = aws_db_instance.main.manage_master_user_password && aws_db_instance.main.password == null
    error_message = "The master password must be managed by RDS, not by Terraform."
  }
}

run "database_is_recoverable" {
  command = plan

  assert {
    condition     = aws_db_instance.main.backup_retention_period >= 1 && aws_db_instance.main.deletion_protection
    error_message = "Backups and deletion protection must be on."
  }
  assert {
    condition     = length(distinct(aws_subnet.db[*].availability_zone)) == 2
    error_message = "The database subnets must cover two availability zones, or Multi-AZ cannot work."
  }
  assert {
    condition     = one([for p in aws_db_parameter_group.main.parameter : p.value if p.name == "rds.logical_replication"]) == "1"
    error_message = "Rollback needs logical replication on RDS."
  }
}

run "teardown_leaves_nothing" {
  command = plan

  assert {
    condition     = aws_db_instance.main.skip_final_snapshot && aws_db_instance.main.delete_automated_backups && aws_secretsmanager_secret.app.recovery_window_in_days == 0
    error_message = "Destroy must not leave snapshots, backups or secrets behind."
  }
}

run "cheap_by_default" {
  command = plan

  assert {
    condition     = aws_db_instance.main.multi_az == false && aws_db_instance.main.max_allocated_storage <= 50
    error_message = "Multi-AZ must be a choice, and storage growth must be limited."
  }
}

run "relay_can_be_removed" {
  command = plan
  variables {
    relay_enabled = false
  }

  assert {
    condition     = length(aws_instance.relay) == 0
    error_message = "relay_enabled = false must remove the relay."
  }
}

run "backups_cannot_be_disabled" {
  command = plan
  variables {
    backup_retention_days = 0
  }
  expect_failures = [var.backup_retention_days]
}
