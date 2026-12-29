output "db_endpoint" {
  value = aws_db_instance.main.address
}

# Names and addresses only. The scripts read passwords from Secrets Manager.
output "scripts_env" {
  description = "Written to .state/aws.env by scripts/aws/up.sh"
  value       = <<-EOT
    export AWS_REGION=${var.region}
    PROJECT=${var.project}
    DB_INSTANCE_ID=${aws_db_instance.main.identifier}
    DB_ENDPOINT=${aws_db_instance.main.address}
    DB_NAME=${var.db_name}
    DB_CLASS=${var.instance_class}
    DB_SUBNET_GROUP=${aws_db_subnet_group.main.name}
    DB_SECURITY_GROUP=${aws_security_group.db.id}
    DB_PARAMETER_GROUP=${aws_db_parameter_group.main.name}
    MASTER_SECRET_ARN='${aws_db_instance.main.master_user_secret[0].secret_arn}'
    APP_SECRET_ARN='${aws_secretsmanager_secret.app.arn}'
    VPC_ID=${aws_vpc.main.id}
    RELAY_ID=${try(aws_instance.relay[0].id, "")}
    RELAY_IP=${try(aws_instance.relay[0].private_ip, "")}
    RELAY_PORT=${local.relay_port}
  EOT
}
