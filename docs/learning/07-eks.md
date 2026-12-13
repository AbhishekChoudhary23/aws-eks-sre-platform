# Chapter 7: Amazon EKS

## Why it exists

Running Kubernetes yourself means operating the control plane: keeping `etcd` backed up, the API server highly available, certificates rotated and versions upgraded. That is a job in itself.

**Amazon EKS** (Elastic Kubernetes Service) runs the control plane for you. You get a standard Kubernetes API endpoint and pay $0.10 an hour for it. You still own the worker nodes, the networking choices, and how pods get AWS permissions. This chapter covers those AWS-specific pieces.

## Core ideas

### What AWS manages and what you manage

| AWS manages | You manage |
|-------------|------------|
| API server, `etcd`, scheduler, controllers | Worker nodes (with help from managed node groups) |
| Control plane availability across AZs | Add-ons and their versions |
| Control plane patching | Kubernetes version upgrades (you trigger them) |
| | IAM, networking, your workloads |

### Managed node groups

A **managed node group** is a set of EC2 instances that EKS creates and joins to the cluster. You choose the instance type and count; EKS handles the Auto Scaling group, the machine image, and replacing nodes safely during upgrades.

### Add-ons

Core cluster components installed and versioned through the EKS API:

| Add-on | Job |
|--------|-----|
| `vpc-cni` | Gives each pod a real IP address from the VPC subnets |
| `kube-proxy` | Makes Services work on each node |
| `coredns` | DNS inside the cluster |
| `metrics-server` | CPU and memory numbers for `kubectl top` and the HPA |

**The VPC CNI matters.** On EKS, a pod's IP is a real VPC address (you saw `10.20.11.126` in the database connections). That is why the load balancer can send traffic directly to pods, and why security group rules can apply to pod traffic.

### Cluster access: who may use kubectl

AWS identities must be mapped to Kubernetes permissions. The modern way is **access entries**: you register an IAM role or user with the cluster and attach an access policy such as cluster admin.

When you run `aws eks update-kubeconfig`, it writes a config that makes `kubectl` call `aws eks get-token` for each request. The cluster verifies that token with IAM, then looks up your access entry.

### IRSA: AWS permissions for one pod

This is the most important EKS concept and a favourite interview topic.

**The problem.** Fluent Bit must call OpenSearch with AWS credentials. The nodes have an IAM role, and any pod could borrow it. But then *every* pod on the node would hold those permissions. That breaks least privilege.

**The solution: IAM Roles for Service Accounts.** Each pod runs as a Kubernetes **ServiceAccount**. IRSA lets one ServiceAccount assume one IAM role, and nothing else can.

How it works, step by step:

1. Every EKS cluster has an **OIDC issuer**: a URL that signs identity tokens for ServiceAccounts.
2. You register that issuer in IAM as an **OIDC identity provider**. IAM now trusts tokens signed by this cluster.
3. You create an IAM role whose **trust policy** says: "allow a token from this cluster, but only if its subject is `system:serviceaccount:logging:fluent-bit`".
4. You annotate the ServiceAccount with the role's ARN.
5. When the pod starts, EKS injects a signed token file and two environment variables into it.
6. The AWS SDK inside the pod finds them, calls AWS STS `AssumeRoleWithWebIdentity`, and receives temporary credentials for that role.

The pod never holds a long-lived key. The credentials expire and refresh automatically. Another pod in another namespace cannot get them, because its token has a different subject.

### AWS Load Balancer Controller

Kubernetes does not know how to create an AWS load balancer. The **AWS Load Balancer Controller** is a program running in the cluster that watches Ingress objects and creates and configures ALBs to match. It needs AWS permissions, so it uses IRSA too.

**Target type** decides where the ALB sends traffic:

- `instance`: to a port on each node, which then forwards to a pod. One extra hop.
- `ip`: straight to pod IP addresses. Possible because of the VPC CNI. This project uses `ip`.

### Kubernetes version support

Each Kubernetes version gets about 14 months of **standard support** on EKS. After that it enters **extended support**, and the control plane price rises from $0.10 to $0.60 an hour. Staying current is a cost issue as well as a security one.

## In this project

Everything is in [terraform/platform/eks.tf](../../terraform/platform/eks.tf) and [terraform/platform/irsa.tf](../../terraform/platform/irsa.tf).

### The cluster

```hcl
resource "aws_eks_cluster" "main" {
  name     = var.cluster_name
  version  = var.kubernetes_version
  role_arn = aws_iam_role.cluster.arn

  access_config {
    authentication_mode                         = "API_AND_CONFIG_MAP"
    bootstrap_cluster_creator_admin_permissions = true
  }

  vpc_config {
    subnet_ids              = concat(aws_subnet.private[*].id, aws_subnet.public[*].id)
    endpoint_public_access  = true
    endpoint_private_access = true
  }
}
```

- `role_arn` is the role the control plane itself uses to manage AWS resources.
- `bootstrap_cluster_creator_admin_permissions` makes whoever runs Terraform a cluster admin.
- `endpoint_public_access` lets you run `kubectl` from your laptop. `endpoint_private_access` lets nodes and the ops host reach the API without leaving the VPC.

### The node group

```hcl
resource "aws_eks_node_group" "main" {
  subnet_ids     = aws_subnet.private[*].id
  ami_type       = "AL2023_x86_64_STANDARD"
  capacity_type  = "ON_DEMAND"
  instance_types = [var.node_instance_type]   # m7i-flex.large

  scaling_config {
    min_size     = 1
    desired_size = var.node_desired_size      # 2
    max_size     = var.node_max_size          # 2
  }
}
```

Nodes are in **private** subnets. They have no public IP. `m7i-flex.large` has 2 vCPUs and 8 GiB of memory.

### Add-on ordering

```hcl
resource "aws_eks_addon" "pre_node" {
  for_each = toset(["vpc-cni", "kube-proxy"])
  ...
}

resource "aws_eks_addon" "post_node" {
  for_each   = toset(["coredns", "metrics-server"])
  depends_on = [aws_eks_node_group.main]
}
```

Networking add-ons must exist before nodes join, or nodes never become `Ready`. CoreDNS and metrics-server are ordinary pods and need nodes to run on. The node group in turn depends on `pre_node`. This is a real example of ordering Terraform cannot infer by itself.

### The OIDC provider

```hcl
data "tls_certificate" "eks" {
  url = aws_eks_cluster.main.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks" {
  url             = aws_eks_cluster.main.identity[0].oidc[0].issuer
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.eks.certificates[0].sha1_fingerprint]
}
```

This is step 2 of the IRSA flow.

### The IRSA trust policy

```hcl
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
      variable = "${local.oidc_host}:sub"
      values   = [each.value]
    }
  }
}
```

The `sub` condition is the security boundary. Without it, any ServiceAccount in the cluster could assume the role.

### Fluent Bit's permissions

```hcl
resource "aws_iam_role_policy" "fluentbit" {
  policy = jsonencode({
    Statement = [{
      Effect   = "Allow"
      Action   = ["es:ESHttp*"]
      Resource = "${aws_opensearch_domain.logs.arn}/*"
    }]
  })
}
```

One action family on one domain. That is least privilege in practice.

### Connecting role to ServiceAccount

Step 4 happens in [scripts/up.sh](../../scripts/up.sh):

```bash
helm upgrade --install fluent-bit fluent/fluent-bit \
  --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$FLUENTBIT_ROLE" \
```

### Access for the ops host

```hcl
resource "aws_eks_access_entry" "ops" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_iam_role.ops.arn
}

resource "aws_eks_access_policy_association" "ops" {
  policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
  access_scope { type = "cluster" }
}
```

This is why `kubectl get nodes` works from the ops host with no credentials copied to it.

### Installing the controller

From [scripts/up.sh](../../scripts/up.sh):

```bash
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
  --namespace kube-system \
  --set clusterName="$CLUSTER" \
  --set region="$REGION" \
  --set vpcId="$VPC_ID" \
  --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$(tf_out platform alb_controller_role_arn)"
```

Its IAM policy is the official one from the project's repository, saved at [terraform/platform/policies/alb-controller.json](../../terraform/platform/policies/alb-controller.json).

## See it yourself

```bash
aws eks describe-cluster --name incident-desk-eks --region ap-south-1 --query "cluster.{version:version,status:status,endpoint:endpoint,oidc:identity.oidc.issuer}"
```

```bash
aws eks list-addons --cluster-name incident-desk-eks --region ap-south-1
```

The nodes, and the system pods that the add-ons and the controller run as (`coredns`, `metrics-server`, `aws-load-balancer-controller` in `kube-system`):

![Cluster](../screenshots/01-cluster.png)

The Ingress with the load balancer address the controller created for it:

![Workloads](../screenshots/02-workloads.png)

The result of IRSA working: Fluent Bit, holding only its own role, delivered these records to OpenSearch.

![Logs delivered](../screenshots/21-dashboards-app-logs.png)

See IRSA from inside the Fluent Bit pod:

```bash
kubectl -n logging get sa fluent-bit -o yaml
```

Look for the `eks.amazonaws.com/role-arn` annotation.

```bash
kubectl -n logging exec ds/fluent-bit -- env
```

Look for `AWS_ROLE_ARN` and `AWS_WEB_IDENTITY_TOKEN_FILE`. Those two variables are the whole mechanism.

See the load balancer the controller built:

```bash
kubectl -n app get ingress
```

```bash
aws elbv2 describe-target-groups --region ap-south-1 --query "TargetGroups[].[TargetGroupName,TargetType,HealthCheckPath]" --output table
```

Target type is `ip` and the health check path is `/healthz`.

```bash
kubectl -n kube-system logs deploy/aws-load-balancer-controller --tail=20
```

Pods have VPC addresses:

```bash
kubectl get pods -A -o wide
```

## Common mistakes

- **Upgrading the controller chart on every deploy.** Each upgrade issued a new webhook certificate. The API server then rejected the webhook with `x509: certificate signed by unknown authority` and no Service could be created. The script now installs it once. See issue 6 in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md).
- **Wrong `sub` in the trust policy.** A typo in the namespace or ServiceAccount name makes the pod fail with `AccessDenied` on `AssumeRoleWithWebIdentity`.
- **Missing subnet tags.** The controller cannot place the ALB (Chapter 2).
- **Destroying the cluster before deleting Ingresses.** The ALB and its security groups are orphaned and block VPC deletion.
- **Running out of pod IPs.** Each instance type supports a fixed number of pod IPs (29 on `m7i-flex.large` by default).
- **Hitting the vCPU quota.** New accounts have low limits. This account allows 8; the design uses 6. `up.sh` checks before starting.

## Beyond this project

- **EKS Pod Identity.** A newer alternative to IRSA with no OIDC provider to manage and simpler trust policies. The role is linked to a ServiceAccount through the EKS API. IRSA was chosen here because Fluent Bit and the controller have long-standing support for it.
- **Karpenter.** Adds and removes nodes in seconds, choosing instance types to fit pending pods. The common replacement for Cluster Autoscaler.
- **Fargate.** Run pods without managing nodes at all.
- **EKS Auto Mode.** AWS manages nodes, load balancing and storage for you.
- **Spot instances.** Up to 90% cheaper nodes that can be reclaimed with two minutes' notice.
- **Private-only API endpoint.** Disable public access and reach the API through a VPN or the ops host.
- **Cluster upgrades.** Control plane first, then add-ons, then nodes, one minor version at a time.
- **EBS CSI driver.** Needed for pods that want persistent disks.
- **Security groups for pods and prefix delegation.** Finer network control and more pod IPs per node.
- **eksctl.** A command-line tool that creates EKS clusters. Common in tutorials; Terraform is more common in teams.

## Check yourself

1. What does AWS manage in EKS, and what do you still manage?
2. Explain IRSA in five steps.
3. What stops a pod in the `app` namespace from using Fluent Bit's IAM role?
4. Why must `vpc-cni` be installed before the node group and `coredns` after?
5. What does target type `ip` mean, and what makes it possible on EKS?
6. Why does staying on an old Kubernetes version cost money?
7. How does `kubectl` on your laptop prove who you are to the cluster?

## References

- Amazon EKS user guide: https://docs.aws.amazon.com/eks/latest/userguide/what-is-eks.html
- IAM roles for service accounts: https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html
- EKS Pod Identity: https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html
- Access entries: https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html
- Kubernetes version lifecycle on EKS: https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html
- EKS best practices guide: https://docs.aws.amazon.com/eks/latest/best-practices/introduction.html
- AWS Load Balancer Controller: https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/
- EKS Workshop (free, hands-on): https://www.eksworkshop.com/
- Karpenter: https://karpenter.sh/docs/
