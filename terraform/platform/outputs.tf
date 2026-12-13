output "region" {
  value = var.region
}

output "cluster_name" {
  value = aws_eks_cluster.main.name
}

output "vpc_id" {
  value = aws_vpc.main.id
}

output "alb_controller_role_arn" {
  value = aws_iam_role.alb.arn
}

output "fluentbit_role_arn" {
  value = aws_iam_role.fluentbit.arn
}

output "db_host" {
  value = aws_db_instance.main.address
}

output "db_name" {
  value = var.db_name
}

output "db_username" {
  value = var.db_username
}

output "db_password" {
  value     = random_password.db.result
  sensitive = true
}

output "opensearch_endpoint" {
  value = aws_opensearch_domain.logs.endpoint
}

output "opensearch_username" {
  value = "admin"
}

output "opensearch_password" {
  value     = random_password.opensearch.result
  sensitive = true
}

output "ops_instance_id" {
  value = aws_instance.ops.id
}
