terraform {
  required_version = ">= 1.11" # write-only arguments and S3 lock files

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  # Filled in from backend.hcl, which scripts/aws/bootstrap.sh writes.
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = var.project, ManagedBy = "terraform", Stack = "rds" }
  }
}
