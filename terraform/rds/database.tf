resource "aws_db_subnet_group" "main" {
  name       = var.project
  subnet_ids = aws_subnet.db[*].id
}

resource "aws_db_parameter_group" "main" {
  name_prefix = "${var.project}-pg${var.engine_major_version}-"
  family      = "postgres${var.engine_major_version}"

  # Needed on RDS for rollback, when it becomes the publisher.
  parameter {
    name         = "rds.logical_replication"
    value        = "1"
    apply_method = "pending-reboot"
  }
  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  # A forgotten slot may keep 10 GB of WAL, then it is dropped instead of
  # filling the disk.
  parameter {
    name  = "max_slot_wal_keep_size"
    value = "10240"
  }
  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }
  parameter {
    name  = "log_lock_waits"
    value = "1"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Created here so that it has a retention period. RDS would keep logs forever.
resource "aws_cloudwatch_log_group" "postgresql" {
  name              = "/aws/rds/instance/${var.project}/postgresql"
  retention_in_days = 7
}

resource "aws_db_instance" "main" {
  identifier     = var.project
  engine         = "postgres"
  engine_version = var.engine_major_version
  instance_class = var.instance_class
  multi_az       = var.multi_az

  storage_type          = "gp3"
  allocated_storage     = var.allocated_storage_gb
  max_allocated_storage = var.max_allocated_storage_gb
  storage_encrypted     = true

  db_name                     = var.db_name
  username                    = "dbadmin"
  manage_master_user_password = true # RDS creates, stores and rotates it; Terraform never sees it

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.main.name

  backup_retention_period = var.backup_retention_days
  backup_window           = "20:00-20:30" # UTC
  maintenance_window      = "sun:21:00-sun:21:30"
  copy_tags_to_snapshot   = true

  auto_minor_version_upgrade      = true
  apply_immediately               = true
  enabled_cloudwatch_logs_exports = ["postgresql"]
  performance_insights_enabled    = true # 7 days are free

  # teardown.sh switches this off first. The two settings after it are for a lab
  # that must leave nothing behind; reverse both for a real production database.
  deletion_protection      = true
  skip_final_snapshot      = true
  delete_automated_backups = true

  depends_on = [aws_cloudwatch_log_group.postgresql]
}

# ---- Application password ----------------------------------------------------------
# Ephemeral and write-only: it goes to Secrets Manager and is never in the state.
ephemeral "random_password" "app" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "app" {
  name                    = "${var.project}/app"
  description             = "Login of the application role on RDS"
  recovery_window_in_days = 0 # teardown deletes it at once
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id = aws_secretsmanager_secret.app.id
  secret_string_wo = jsonencode({
    username = var.app_user
    password = ephemeral.random_password.app.result
  })
  secret_string_wo_version = 1 # raise to change the password
}
