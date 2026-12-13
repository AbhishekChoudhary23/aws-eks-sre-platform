# Chapter 5: Terraform

## Why it exists

You could create this platform by clicking in the AWS console. It would take an hour, you would forget a step the second time, nobody could review what you did, and deleting it all cleanly would be guesswork.

**Infrastructure as Code (IaC)** means describing infrastructure in text files. Terraform reads those files and makes AWS match them. The files can be reviewed, versioned in Git, and run again to rebuild everything identically. Destroying is one command.

This project defines 50 AWS resources in about 600 lines.

## Core ideas

### Provider

Terraform itself knows nothing about AWS. A **provider** is a plugin that teaches it one platform's API. This project uses three:

| Provider | Used for |
|----------|----------|
| `aws` | Every AWS resource |
| `random` | Generating the database and OpenSearch passwords |
| `tls` | Reading the cluster's certificate fingerprint for IRSA |

### Resource

A **resource** is one thing Terraform manages. The syntax is `resource "<type>" "<local name>"`:

```hcl
resource "aws_vpc" "main" {
  cidr_block = "10.20.0.0/16"
}
```

The type (`aws_vpc`) comes from the provider. The local name (`main`) is yours, used to refer to it elsewhere as `aws_vpc.main`.

### References and the dependency graph

Resources refer to each other's attributes:

```hcl
resource "aws_subnet" "private" {
  vpc_id = aws_vpc.main.id
}
```

From that reference Terraform knows the VPC must exist first. It builds a **dependency graph** of all resources and creates them in the right order, running independent ones in parallel. You almost never specify order by hand.

When there is a dependency Terraform cannot see, you state it with `depends_on`. Example from this project: the ops host must wait for the private route table association, because it needs internet access through the NAT gateway to register with SSM, yet nothing in its configuration mentions the route.

### State

Terraform records what it created in a **state file**. State maps each resource in your code to a real ID in AWS (`aws_vpc.main` is `vpc-0bf4fb9fe6911e45d`).

State is how Terraform knows the difference between "create this" and "this already exists, leave it". Without state, it would create duplicates on every run.

State has three rules:

1. **Store it remotely.** If it is only on your laptop and the laptop dies, Terraform forgets everything it built. This project stores it in an S3 bucket.
2. **Lock it.** Two people applying at once would corrupt it. A lock prevents that.
3. **Treat it as secret.** State holds every attribute, including generated passwords, in plain text.

### The workflow

| Command | What it does |
|---------|--------------|
| `terraform init` | Downloads providers and connects to the state backend |
| `terraform validate` | Checks syntax and argument names. Needs no AWS access |
| `terraform plan` | Compares code, state and reality; shows what would change. Changes nothing |
| `terraform apply` | Makes the changes |
| `terraform destroy` | Deletes everything in the state |

`plan` is the safety net. It prints `+` for create, `~` for change, `-` for destroy. Read it before every apply.

### Variables, locals, outputs

- A **variable** is an input, with an optional default.
- A **local** is a named value computed inside the configuration.
- An **output** is a value Terraform prints after apply, for people or scripts to use.

### Data sources

A **data source** reads something that already exists instead of creating it:

```hcl
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}
```

This asks AWS for the current Amazon Linux 2023 image ID, so the code never hardcodes one that goes stale.

### count and for_each

To create several similar resources:

- `count = 2` creates numbered copies: `aws_subnet.public[0]`, `aws_subnet.public[1]`.
- `for_each` creates named copies from a set or map: `aws_eks_addon.pre_node["vpc-cni"]`.

Prefer `for_each` when the items have names. With `count`, removing the first item renumbers the rest and Terraform wants to recreate them.

## In this project

### Two stacks

| Stack | Folder | Contents | Lifetime |
|-------|--------|----------|----------|
| bootstrap | [terraform/bootstrap/](../../terraform/bootstrap/) | ECR repository | Kept between sessions |
| platform | [terraform/platform/](../../terraform/platform/) | Everything else (48 resources) | Destroyed after each session |

A **stack** here means a separate folder with its own state. Splitting them lets you destroy the expensive platform while keeping the images. It also limits damage: a mistake in one stack cannot touch the other.

### Files in the platform stack

| File | Contents |
|------|----------|
| `versions.tf` | Terraform version, providers, state backend |
| `variables.tf` | Every adjustable input and its default |
| `vpc.tf` | Network (Chapter 2) |
| `eks.tf` | Cluster, node group, add-ons, OIDC provider (Chapter 7) |
| `irsa.tf` | IAM roles for pods (Chapter 7) |
| `rds.tf` | Database (Chapter 9) |
| `opensearch.tf` | Log search domain (Chapter 10) |
| `opshost.tf` | The EC2 ops host (Chapter 11) |
| `outputs.tf` | Values the deploy script needs |

Terraform reads every `.tf` file in a folder as one configuration. The split into files is only for humans.

### The backend

From [terraform/platform/versions.tf](../../terraform/platform/versions.tf):

```hcl
backend "s3" {
  bucket       = "<state-bucket>"
  key          = "incident-desk/platform.tfstate"
  region       = "ap-south-1"
  encrypt      = true
  use_lockfile = true
}
```

`key` is the path inside the bucket. `encrypt` encrypts the file at rest. `use_lockfile` makes Terraform create a lock file in the same bucket while it runs. Older setups used a DynamoDB table for locking.

### Default tags

```hcl
provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
      Stack     = "platform"
    }
  }
}
```

Every resource gets these tags automatically. The Ansible inventory later finds the ops host by the `Project` tag (Chapter 11).

### Variables that encode decisions

From [terraform/platform/variables.tf](../../terraform/platform/variables.tf):

```hcl
variable "kubernetes_version" {
  description = "Keep this on a version in EKS standard support. Extended support costs six times more."
  type        = string
  default     = "1.37"
}

# vCPU budget: account quota is 8. Two nodes (4) plus the ops host (2) uses 6.
variable "node_instance_type" {
  type    = string
  default = "m7i-flex.large"
}
```

A good variable description or comment says *why* the value is what it is.

### Generated secrets and sensitive outputs

```hcl
resource "random_password" "db" {
  length  = 24
  special = false
}

output "db_password" {
  value     = random_password.db.result
  sensitive = true
}
```

`sensitive = true` hides the value in normal output (`<sensitive>`). It is still stored in state, and `terraform output -raw db_password` prints it. The deploy script uses that to create the Kubernetes Secret.

### for_each in practice

From [terraform/platform/eks.tf](../../terraform/platform/eks.tf):

```hcl
resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ])
  role       = aws_iam_role.node.name
  policy_arn = each.value
}
```

Four attachments from one block.

### How the script reads outputs

From [scripts/lib.sh](../../scripts/lib.sh):

```bash
tf_out() { terraform -chdir="$ROOT/terraform/$1" output -raw "$2" | tr -d '\r'; }
```

Then `CLUSTER="$(tf_out platform cluster_name)"`. Terraform outputs are the hand-off point between the infrastructure layer and everything after it.

## See it yourself

```bash
terraform -chdir=terraform/platform state list
```

Lists all 48 resources by their code address.

```bash
terraform -chdir=terraform/platform state show aws_vpc.main
```

Shows every attribute of one resource.

```bash
terraform -chdir=terraform/platform plan -lock=false
```

With the platform up and unchanged, this prints `No changes`:

![Terraform no drift](../screenshots/03-terraform.png)

Try an experiment without applying: change `node_desired_size` default to `3` in `variables.tf`, run `plan`, read the `~` line, then undo the edit.

```bash
terraform -chdir=terraform/platform graph
```

Prints the dependency graph in DOT format.

## Common mistakes

- **Skipping `plan`.** The plan is where you catch a change that would destroy a database.
- **Editing resources in the console.** Reality then differs from state. This is called **drift**. The next plan shows it and wants to revert it.
- **Trusting `validate` alone.** It caught a wrong value in this project (`tls_security_policy`), but only `plan` and `apply` find problems that need the real API. See issue 1 in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md).
- **Committing state or `.terraform/` to Git.** Both are in [.gitignore](../../.gitignore). State contains passwords.
- **Resources Terraform does not own.** The load balancer here is created by Kubernetes. `terraform destroy` cannot see it, and the VPC delete hangs. `scripts/down.sh` removes it first.
- **Unpinned provider versions.** A new major version can change behaviour. This project pins `~> 6.0`, meaning any 6.x.

## Beyond this project

- **Modules.** A module is a reusable folder of resources with inputs and outputs, called like a function. The earlier project used `modules/vpc`, `modules/eks`. This one keeps files flat for readability. At work you will meet community modules such as `terraform-aws-modules/vpc/aws`.
- **Workspaces and environments.** Ways to run the same code for dev, staging and prod with separate state. Many teams use separate folders or tools such as Terragrunt instead.
- **`terraform import` and `moved` blocks.** Bring an existing resource under management, or rename one without recreating it.
- **`lifecycle` rules.** `prevent_destroy` blocks accidental deletion; `ignore_changes` tells Terraform to stop caring about an attribute (used here for the ops host AMI); `create_before_destroy` avoids downtime on replacement.
- **Remote operations.** HCP Terraform and Atlantis run plan and apply from pull requests instead of laptops.
- **Policy as code.** Tools such as OPA, Sentinel, `tfsec` and `checkov` reject insecure configurations before apply.
- **OpenTofu.** An open-source fork of Terraform with the same language.
- **Other IaC tools.** CloudFormation (AWS only, used in the earlier project), Pulumi (real programming languages), AWS CDK.
- **Provisioners.** `local-exec` and `remote-exec` run scripts from Terraform. They are a last resort; configuration belongs in Ansible or in the image.

## Check yourself

1. What is state, and what would happen if you deleted it and ran `apply`?
2. What does `plan` do that `validate` cannot?
3. How does Terraform decide the order to create resources in?
4. Why are there two stacks in this project?
5. What is drift, and how do you detect it?
6. Where is the database password stored, and what does `sensitive = true` actually hide?
7. When would you choose `for_each` over `count`?

## References

- Terraform AWS get-started tutorials: https://developer.hashicorp.com/terraform/tutorials/aws-get-started
- Terraform language reference: https://developer.hashicorp.com/terraform/language
- State: https://developer.hashicorp.com/terraform/language/state
- S3 backend: https://developer.hashicorp.com/terraform/language/backend/s3
- AWS provider documentation (every resource and argument): https://registry.terraform.io/providers/hashicorp/aws/latest/docs
- Modules: https://developer.hashicorp.com/terraform/language/modules
