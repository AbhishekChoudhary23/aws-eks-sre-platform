variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "project" {
  type    = string
  default = "incident-desk"
}

variable "cluster_name" {
  type    = string
  default = "incident-desk-eks"
}

variable "kubernetes_version" {
  description = "Keep this on a version in EKS standard support. Extended support costs six times more."
  type        = string
  default     = "1.37"
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "availability_zones" {
  type    = list(string)
  default = ["ap-south-1a", "ap-south-1b"]
}

variable "public_subnet_cidrs" {
  type    = list(string)
  default = ["10.20.0.0/24", "10.20.1.0/24"]
}

variable "private_subnet_cidrs" {
  type    = list(string)
  default = ["10.20.10.0/24", "10.20.11.0/24"]
}

# vCPU budget: account quota is 8. Two nodes (4) plus the ops host (2) uses 6.
variable "node_instance_type" {
  type    = string
  default = "m7i-flex.large"
}

variable "node_desired_size" {
  type    = number
  default = 2
}

variable "node_max_size" {
  type    = number
  default = 2
}

variable "ops_instance_type" {
  type    = string
  default = "t3.small"
}

variable "db_instance_class" {
  description = "db.t4g.micro and db.t3.micro are the classes available on the AWS Free plan."
  type        = string
  default     = "db.t4g.micro"
}

variable "db_engine_version" {
  type    = string
  default = "18"
}

variable "db_name" {
  type    = string
  default = "incidents"
}

variable "db_username" {
  type    = string
  default = "incident_app"
}

variable "opensearch_version" {
  type    = string
  default = "OpenSearch_2.19"
}

variable "opensearch_instance_type" {
  description = "Stay on t3.small.search or t3.medium.search to keep credit burn low."
  type        = string
  default     = "t3.small.search"
}

variable "opensearch_volume_gb" {
  type    = number
  default = 10
}
