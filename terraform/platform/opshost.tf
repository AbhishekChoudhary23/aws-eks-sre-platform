# Ops host: private subnet, no SSH key, no public IP. Reached only through SSM.
# Ansible configures it; it also carries the port-forward to OpenSearch Dashboards.

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_iam_role" "ops" {
  name               = "${var.project}-ops-host"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ops_ssm" {
  role       = aws_iam_role.ops.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "ops" {
  name = "eks-describe"
  role = aws_iam_role.ops.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["eks:DescribeCluster", "eks:ListClusters"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_instance_profile" "ops" {
  name = "${var.project}-ops-host"
  role = aws_iam_role.ops.name
}

resource "aws_security_group" "ops" {
  name        = "${var.project}-ops-host"
  description = "Ops host: no inbound, all outbound"
  vpc_id      = aws_vpc.main.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project}-ops-host"
  }
}

# Lets the ops host reach the private EKS API endpoint.
resource "aws_security_group_rule" "ops_to_eks_api" {
  type                     = "ingress"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = local.node_sg
  source_security_group_id = aws_security_group.ops.id
  description              = "Ops host to Kubernetes API"
}

resource "aws_instance" "ops" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.ops_instance_type
  subnet_id              = aws_subnet.private[0].id
  vpc_security_group_ids = [aws_security_group.ops.id]
  iam_instance_profile   = aws_iam_instance_profile.ops.name

  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  tags = {
    Name = "${var.project}-ops-host"
    Role = "ops-host"
  }

  lifecycle {
    ignore_changes = [ami]
  }

  # The instance registers with SSM through the NAT gateway.
  depends_on = [aws_route_table_association.private]
}
