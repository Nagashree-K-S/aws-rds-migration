variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "project" {
  description = "Prefix for every resource name, and the Project tag that teardown checks look for."
  type        = string
  default     = "rds-migration"
}

variable "alert_email" {
  description = "Receives alarms and RDS events. AWS sends a confirmation link first."
  type        = string
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "db_name" {
  type    = string
  default = "shop"
}

variable "app_user" {
  description = "Same role name the application uses on the source."
  type        = string
  default     = "shop_app"
}

variable "engine_major_version" {
  description = "Major version only, so AWS chooses the current minor version."
  type        = string
  default     = "17"
  validation {
    condition     = can(regex("^[0-9]{2}$", var.engine_major_version))
    error_message = "Use a major version such as 17."
  }
}

variable "instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "allocated_storage_gb" {
  type    = number
  default = 20
  validation {
    condition     = var.allocated_storage_gb >= 20
    error_message = "RDS gp3 storage starts at 20 GB."
  }
}

variable "max_allocated_storage_gb" {
  description = "Storage autoscaling stops here. It also limits the cost, because RDS storage cannot shrink."
  type        = number
  default     = 50
}

variable "multi_az" {
  description = "Doubles the instance and storage price. Turn on for the failover test, or in production."
  type        = bool
  default     = false
}

variable "backup_retention_days" {
  description = "Days of point-in-time recovery. AWS free-plan accounts may only allow a lower value."
  type        = number
  default     = 7
  validation {
    condition     = var.backup_retention_days >= 1 && var.backup_retention_days <= 35
    error_message = "Backups must stay on: 1 to 35 days."
  }
}

variable "relay_enabled" {
  description = "The relay carries migration traffic. Set to false once migration is finished."
  type        = bool
  default     = true
}
