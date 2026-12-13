# Chapter 2: AWS foundations and networking

## Why it exists

Every resource in this project lives inside a network you define. If the network is wrong, nothing else works: pods cannot pull images, the database is exposed to the internet, or the load balancer cannot find the pods. Networking is also where most real security comes from.

## Core ideas

### Account, region, Availability Zone

- An **account** is your container for everything in AWS, and the unit of billing.
- A **region** is a geographic area with its own copy of AWS services. This project uses `ap-south-1` (Mumbai). Resources in one region are invisible from another.
- An **Availability Zone (AZ)** is one or more data centres inside a region, with separate power and networking. Mumbai has `ap-south-1a`, `1b` and `1c`. This project uses two. Spreading across AZs means one data centre failing does not take everything down.

### VPC

A **Virtual Private Cloud** is your own private network inside AWS. Think of it as a fenced plot of land. Nothing gets in or out unless you build a gate.

You choose its address range using **CIDR notation**. This project uses `10.20.0.0/16`:

- `10.20.0.0` is the starting address.
- `/16` means the first 16 bits are fixed, leaving 16 bits free. That gives 65,536 addresses, from `10.20.0.0` to `10.20.255.255`.
- A bigger number after the slash means a smaller range. `/24` is 256 addresses.

Addresses starting with `10.` are private. They work inside your network and are not reachable from the internet.

### Subnets

A **subnet** is a slice of the VPC range that lives in exactly one AZ. This project has four:

| Subnet | Range | AZ | Type |
|--------|-------|----|------|
| public 1 | `10.20.0.0/24` | ap-south-1a | public |
| public 2 | `10.20.1.0/24` | ap-south-1b | public |
| private 1 | `10.20.10.0/24` | ap-south-1a | private |
| private 2 | `10.20.11.0/24` | ap-south-1b | private |

What makes a subnet "public" or "private" is only its **route table**: the list of rules saying where traffic should go.

### Internet gateway and route tables

An **internet gateway** is the VPC's door to the internet. A subnet is public when its route table says "send internet traffic (`0.0.0.0/0`) to the internet gateway".

`0.0.0.0/0` means "any address". It is the default route: where to send traffic that matches nothing more specific.

### NAT gateway

Machines in private subnets still need to reach out: nodes download container images, the ops host installs packages. They must not be reachable from outside.

A **NAT gateway** solves this. It sits in a public subnet with a public IP address. Private machines send outbound traffic to it; it forwards the traffic using its own address and passes the replies back. Nothing on the internet can start a connection inward.

Analogy: a receptionist who places calls for staff. Staff can call out. Outside callers only ever reach the receptionist, who does not connect them.

The private route table says "send `0.0.0.0/0` to the NAT gateway".

**Cost note.** A NAT gateway costs about $0.056 an hour in Mumbai whether it is used or not. This project has one instead of one per AZ. That saves money and costs resilience: if `ap-south-1a` fails, private machines in `1b` lose internet access.

### Security groups

A **security group** is a firewall attached to a resource. Its rules say which traffic is allowed. Everything not allowed is blocked.

Two properties matter:

- **Stateful.** If a request is allowed out, the reply is allowed back in automatically.
- **Rules can name other security groups.** Instead of "allow IP address X", you say "allow anything that carries security group Y". This is the pattern used throughout this project.

The database's rule is: "allow TCP port 5432 from the cluster nodes' security group and from the ops host's security group". No IP addresses appear. If nodes are replaced, the rule still works.

### IAM

**Identity and Access Management** decides who can do what in AWS.

| Concept | Meaning |
|---------|---------|
| User | A person or program with long-lived credentials. You use one to run Terraform |
| Role | An identity with no password. Something *assumes* it and gets temporary credentials |
| Policy | A JSON document listing allowed actions on resources |
| Trust policy | The part of a role that says who may assume it |
| Instance profile | The wrapper that attaches a role to an EC2 instance |

Roles are preferred over users for machines because the credentials are temporary and rotate automatically. Every machine in this project uses a role: the cluster, the nodes, the ops host, Fluent Bit, the load balancer controller.

The guiding rule is **least privilege**: give each identity only what it needs. Fluent Bit's role can do one thing, which is to make HTTP calls to one OpenSearch domain.

## In this project

All of the network is in [terraform/platform/vpc.tf](../../terraform/platform/vpc.tf).

The VPC:

```hcl
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr      # 10.20.0.0/16
  enable_dns_hostnames = true
  enable_dns_support   = true
}
```

A public subnet. The tags are how Kubernetes finds subnets it may place load balancers in:

```hcl
resource "aws_subnet" "public" {
  count                   = length(var.public_subnet_cidrs)
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true

  tags = {
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
    "kubernetes.io/role/elb"                    = "1"
  }
}
```

The single NAT gateway and the private route that uses it:

```hcl
resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }
}
```

A security group that names other groups instead of IP addresses, from [terraform/platform/rds.tf](../../terraform/platform/rds.tf):

```hcl
resource "aws_security_group" "db" {
  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [local.node_sg, aws_security_group.ops.id]
  }
}
```

The ops host's security group has no `ingress` block at all, from [terraform/platform/opshost.tf](../../terraform/platform/opshost.tf). Nothing can connect to it. You will see in Chapter 11 how it is still manageable.

## See it yourself

List the subnets and their ranges:

```bash
aws ec2 describe-subnets --region ap-south-1 --filters Name=tag:Project,Values=incident-desk --query "Subnets[].[CidrBlock,AvailabilityZone,MapPublicIpOnLaunch]" --output table
```

Show that the ops host has no public address, no SSH key and no inbound rules:

![Ops host security](../screenshots/05-opshost-security.png)

Show that the database is not public:

![RDS settings](../screenshots/15-database-rds.png)

Look at pod and node addresses. They all fall inside the private ranges:

```bash
kubectl get pods -n app -o wide
```

## Common mistakes

- **Forgetting the subnet tags.** Without `kubernetes.io/role/elb`, the load balancer controller cannot decide where to put the ALB, and the Ingress never gets an address.
- **Deleting the VPC while a load balancer still exists.** The ALB is created by Kubernetes, not Terraform, so `terraform destroy` does not know about it and the VPC deletion hangs. `scripts/down.sh` removes the ALB first for this reason.
- **Opening a database to `0.0.0.0/0` "just for testing".** It gets scanned within minutes. Use a client inside the network instead (Chapter 9).
- **Overlapping CIDR ranges.** Two networks with the same range cannot be connected later. Pick distinct ranges per environment from the start.
- **Git Bash rewriting paths.** A parameter such as `/aws/service/...` becomes `C:/Program Files/Git/aws/service/...`. This cost time during the build; see issue 2 in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md).

## Beyond this project

- **Network ACLs.** A second, stateless firewall at the subnet level. Most teams leave them open and rely on security groups.
- **VPC endpoints.** Private links from your VPC to AWS services such as S3 and ECR. Traffic stays off the internet and skips the NAT gateway, which cuts data charges. A common next step for this project.
- **VPC peering and Transit Gateway.** Ways to connect several VPCs.
- **VPC Flow Logs.** Records of accepted and rejected connections, used for debugging and audits.
- **Private hosted zones (Route 53).** Private DNS names inside the VPC.
- **IAM policy conditions.** Extra limits on a policy, such as "only from this VPC" or "only with MFA".
- **Service Control Policies and AWS Organizations.** Account-wide guardrails. Not usable here: joining an Organization ends the Free plan.
- **One NAT gateway per AZ.** The production pattern. Costs more, removes the single point of failure.

## Check yourself

1. How many addresses are in `10.20.10.0/24`? In `10.20.0.0/16`?
2. What single thing makes a subnet public?
3. A pod in a private subnet downloads an image from the internet. Which components does the traffic pass through?
4. Why does the database's security group name other security groups instead of IP addresses?
5. What is the difference between an IAM user and an IAM role? Which does the ops host use?
6. What do you lose by having one NAT gateway instead of two?

## References

- Amazon VPC user guide: https://docs.aws.amazon.com/vpc/latest/userguide/what-is-amazon-vpc.html
- NAT gateways: https://docs.aws.amazon.com/vpc/latest/userguide/vpc-nat-gateway.html
- Security groups: https://docs.aws.amazon.com/vpc/latest/userguide/vpc-security-groups.html
- IAM introduction: https://docs.aws.amazon.com/IAM/latest/UserGuide/introduction.html
- IAM security best practices: https://docs.aws.amazon.com/IAM/latest/UserGuide/best-practices.html
- AWS Free plan rules: https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html
- AWS Skill Builder, free courses including Cloud Practitioner Essentials: https://skillbuilder.aws/
