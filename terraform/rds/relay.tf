# A tiny instance that joins this machine to the private network. Nobody can
# connect to it from the internet: it dials out to Systems Manager, and SSH runs
# inside that connection with a key that lives for 60 seconds.
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

data "aws_iam_policy_document" "relay_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "relay" {
  name               = "${var.project}-relay"
  assume_role_policy = data.aws_iam_policy_document.relay_assume.json
}

resource "aws_iam_role_policy_attachment" "relay_ssm" {
  role       = aws_iam_role.relay.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "relay" {
  name = "${var.project}-relay"
  role = aws_iam_role.relay.name
}

resource "aws_instance" "relay" {
  count                       = var.relay_enabled ? 1 : 0
  ami                         = data.aws_ssm_parameter.al2023.insecure_value
  instance_type               = "t4g.nano"
  ebs_optimized               = true
  subnet_id                   = aws_subnet.relay.id
  vpc_security_group_ids      = [aws_security_group.relay.id]
  iam_instance_profile        = aws_iam_instance_profile.relay.name
  associate_public_ip_address = true # outbound only; about a tenth of the price of a NAT gateway
  user_data_replace_on_change = true

  user_data = <<-EOT
    #!/bin/bash
    set -eu
    # clientspecified: lets the tunnel listen on the private address RDS dials.
    cat > /etc/ssh/sshd_config.d/10-relay.conf <<'CONF'
    GatewayPorts clientspecified
    PasswordAuthentication no
    PermitRootLogin no
    ClientAliveInterval 15
    ClientAliveCountMax 3
    CONF
    sshd -t
    systemctl restart sshd
  EOT

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 8
    encrypted   = true
  }

  credit_specification {
    cpu_credits = "standard" # never billed for extra CPU
  }

  tags = { Name = "${var.project}-relay" }

  lifecycle {
    ignore_changes = [ami] # a new AMI must not replace the relay during a migration
  }

  depends_on = [aws_route_table_association.relay, aws_iam_role_policy_attachment.relay_ssm]
}
