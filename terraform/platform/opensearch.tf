resource "random_password" "opensearch" {
  length           = 24
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
  override_special = "!#-_"
}

resource "aws_security_group" "opensearch" {
  name        = "${var.project}-opensearch"
  description = "HTTPS from EKS nodes and the ops host"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "HTTPS"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [local.node_sg, aws_security_group.ops.id]
  }

  tags = {
    Name = "${var.project}-opensearch"
  }
}

# The account already has the AWSServiceRoleForAmazonOpenSearchService role that VPC domains need.
resource "aws_opensearch_domain" "logs" {
  domain_name    = "${var.project}-logs"
  engine_version = var.opensearch_version

  cluster_config {
    instance_type          = var.opensearch_instance_type
    instance_count         = 1
    zone_awareness_enabled = false
  }

  ebs_options {
    ebs_enabled = true
    volume_type = "gp3"
    volume_size = var.opensearch_volume_gb
  }

  vpc_options {
    subnet_ids         = [aws_subnet.private[0].id]
    security_group_ids = [aws_security_group.opensearch.id]
  }

  # Fine-grained access control needs all three of the settings below.
  encrypt_at_rest {
    enabled = true
  }

  node_to_node_encryption {
    enabled = true
  }

  domain_endpoint_options {
    enforce_https       = true
    tls_security_policy = "Policy-Min-TLS-1-2-2019-07"
  }

  advanced_security_options {
    enabled                        = true
    internal_user_database_enabled = true

    master_user_options {
      master_user_name     = "admin"
      master_user_password = random_password.opensearch.result
    }
  }

  # Network access is limited by the security group; identity is enforced by
  # fine-grained access control inside the domain.
  access_policies = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "*" }
      Action    = "es:*"
      Resource  = "arn:aws:es:${var.region}:${data.aws_caller_identity.current.account_id}:domain/${var.project}-logs/*"
    }]
  })
}
