# IAM roles assumed by Kubernetes service accounts through the cluster OIDC provider.

data "aws_iam_policy_document" "irsa_assume" {
  for_each = {
    alb       = "system:serviceaccount:kube-system:aws-load-balancer-controller"
    fluentbit = "system:serviceaccount:logging:fluent-bit"
  }

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = [each.value]
    }
  }
}

# AWS Load Balancer Controller. Policy file is the upstream one, pinned at v3.6.3.
resource "aws_iam_role" "alb" {
  name               = "${var.cluster_name}-alb-controller"
  assume_role_policy = data.aws_iam_policy_document.irsa_assume["alb"].json
}

resource "aws_iam_role_policy" "alb" {
  name   = "alb-controller"
  role   = aws_iam_role.alb.id
  policy = file("${path.module}/policies/alb-controller.json")
}

# Fluent Bit signs its requests to OpenSearch with this role (SigV4).
resource "aws_iam_role" "fluentbit" {
  name               = "${var.cluster_name}-fluent-bit"
  assume_role_policy = data.aws_iam_policy_document.irsa_assume["fluentbit"].json
}

resource "aws_iam_role_policy" "fluentbit" {
  name = "opensearch-write"
  role = aws_iam_role.fluentbit.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["es:ESHttp*"]
      Resource = "${aws_opensearch_domain.logs.arn}/*"
    }]
  })
}
