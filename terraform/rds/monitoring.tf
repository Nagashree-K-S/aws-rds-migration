data "aws_caller_identity" "current" {}

resource "aws_sns_topic" "alerts" {
  name = "${var.project}-alerts"
}

data "aws_iam_policy_document" "alerts" {
  statement {
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com", "events.rds.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  mib = 1024 * 1024
  gib = 1024 * local.mib

  alarms = {
    cpu-high          = { metric = "CPUUtilization", op = "GreaterThanThreshold", threshold = 80, why = "CPU above 80% for 15 minutes" }
    storage-low       = { metric = "FreeStorageSpace", op = "LessThanThreshold", threshold = 0.2 * var.allocated_storage_gb * local.gib, why = "Less than 20% of the initial storage is free" }
    memory-low        = { metric = "FreeableMemory", op = "LessThanThreshold", threshold = 100 * local.mib, why = "Less than 100 MB of memory is free" }
    connections-high  = { metric = "DatabaseConnections", op = "GreaterThanThreshold", threshold = 60, why = "Over 60 connections; a db.t4g.micro allows roughly 80 to 110" }
    slot-lag-high     = { metric = "OldestReplicationSlotLag", op = "GreaterThanThreshold", threshold = local.gib, why = "A subscriber is over 1 GB behind; check scripts/status.sh" }
    wal-disk-use-high = { metric = "TransactionLogsDiskUsage", op = "GreaterThanThreshold", threshold = 5 * local.gib, why = "WAL uses over 5 GB; look for an abandoned replication slot" }
  }
}

resource "aws_cloudwatch_metric_alarm" "db" {
  for_each            = local.alarms
  alarm_name          = "${var.project}-${each.key}"
  alarm_description   = each.value.why
  namespace           = "AWS/RDS"
  metric_name         = each.value.metric
  dimensions          = { DBInstanceIdentifier = aws_db_instance.main.identifier }
  statistic           = "Average"
  comparison_operator = each.value.op
  threshold           = each.value.threshold
  period              = 300
  evaluation_periods  = 3
  treat_missing_data  = each.key == "slot-lag-high" ? "notBreaching" : "missing" # no slot, no metric
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_db_event_subscription" "main" {
  name             = var.project
  sns_topic        = aws_sns_topic.alerts.arn
  source_type      = "db-instance"
  source_ids       = [aws_db_instance.main.identifier]
  event_categories = ["availability", "failover", "failure", "low storage", "maintenance", "recovery"]
  depends_on       = [aws_sns_topic_policy.alerts]
}
