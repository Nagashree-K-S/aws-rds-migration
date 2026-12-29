data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs        = slice(data.aws_availability_zones.available.names, 0, 2)
  relay_port = 5433 # RDS reaches the source database here, through the tunnel
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = var.project }
}

# The default security group allows traffic between its members. Empty it.
resource "aws_default_security_group" "closed" {
  vpc_id = aws_vpc.main.id
}

# ---- Database subnets: no route in from, or out to, the internet --------------
resource "aws_subnet" "db" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  availability_zone = local.azs[count.index]
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 10 + count.index)
  tags              = { Name = "${var.project}-db-${local.azs[count.index]}" }
}

# "route = []" makes Terraform remove any route somebody adds by hand.
resource "aws_route_table" "db" {
  vpc_id = aws_vpc.main.id
  route  = []
  tags   = { Name = "${var.project}-db" }
}

resource "aws_route_table_association" "db" {
  count          = 2
  subnet_id      = aws_subnet.db[count.index].id
  route_table_id = aws_route_table.db.id
}

# ---- Relay subnet: outbound internet only, so the relay can reach SSM ----------
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.project }
}

resource "aws_subnet" "relay" {
  vpc_id            = aws_vpc.main.id
  availability_zone = local.azs[0]
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 0)
  tags              = { Name = "${var.project}-relay" }
}

resource "aws_route_table" "relay" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = { Name = "${var.project}-relay" }
}

resource "aws_route_table_association" "relay" {
  subnet_id      = aws_subnet.relay.id
  route_table_id = aws_route_table.relay.id
}

# ---- Security groups: the only path is relay <-> database -----------------------
resource "aws_security_group" "db" {
  name        = "${var.project}-db"
  description = "RDS instance"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-db" }
}

resource "aws_security_group" "relay" {
  name        = "${var.project}-relay"
  description = "Migration relay"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-relay" }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_relay" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.relay.id
  description                  = "PostgreSQL from the relay"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "db_to_relay" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.relay.id
  description                  = "Logical replication pulls from the source through the relay"
  ip_protocol                  = "tcp"
  from_port                    = local.relay_port
  to_port                      = local.relay_port
}

resource "aws_vpc_security_group_ingress_rule" "relay_from_db" {
  security_group_id            = aws_security_group.relay.id
  referenced_security_group_id = aws_security_group.db.id
  description                  = "Logical replication from RDS"
  ip_protocol                  = "tcp"
  from_port                    = local.relay_port
  to_port                      = local.relay_port
}

resource "aws_vpc_security_group_egress_rule" "relay_to_db" {
  security_group_id            = aws_security_group.relay.id
  referenced_security_group_id = aws_security_group.db.id
  description                  = "PostgreSQL to RDS"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "relay_https" {
  security_group_id = aws_security_group.relay.id
  description       = "HTTPS to Systems Manager"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}
