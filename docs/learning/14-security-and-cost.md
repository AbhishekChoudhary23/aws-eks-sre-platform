# Chapter 14: Security and cost

## Why it exists

Two things end projects: a breach and a bill. Both are easier to design for at the start than to fix later. This chapter gathers the security and cost decisions made across the project into one place, and is honest about what is still missing.

# Part A: Security

## Core ideas

### Defence in depth

No single control is trusted alone. Layers are stacked so that when one fails, the next still holds. For the database:

1. It has no public address.
2. Its subnet has no route from the internet.
3. Its security group accepts only two sources.
4. It requires a password.
5. The connection is encrypted.
6. The data on disk is encrypted.
7. The application user is not a superuser.

An attacker must beat all seven.

### Least privilege

Each identity gets only the permissions its job requires. The question to ask of every permission is "what breaks if I remove this?". If nothing, remove it.

### Attack surface

Everything reachable by an attacker. Reduce it by exposing less. This project exposes one thing to the internet: the load balancer, on port 80.

### Short-lived credentials

A password that never expires is valuable to steal forever. A token that expires in an hour is not. Roles and tokens are preferred over users and keys throughout.

### Shared responsibility

AWS secures the data centres, hardware and managed-service internals. You secure your configuration: who can access what, what is exposed, and what you run.

## In this project

### Network

| Control | Where |
|---------|-------|
| Nodes, database, search domain, ops host in private subnets | [vpc.tf](../../terraform/platform/vpc.tf) |
| Security groups reference each other, not IP ranges | [rds.tf](../../terraform/platform/rds.tf), [opensearch.tf](../../terraform/platform/opensearch.tf) |
| Ops host has no inbound rules | [opshost.tf](../../terraform/platform/opshost.tf) |
| Database `publicly_accessible = false` | [rds.tf](../../terraform/platform/rds.tf) |

![Ops host](../screenshots/05-opshost-security.png)

### Identity

| Identity | Can do | Mechanism |
|----------|--------|-----------|
| Fluent Bit pod | HTTP calls to one OpenSearch domain | IRSA role, scoped by ServiceAccount |
| Load balancer controller pod | Manage load balancers | IRSA role |
| Nodes | Join the cluster, pull images, register with SSM | Instance role |
| Ops host | SSM, describe the cluster, cluster admin | Instance role and EKS access entry |
| Fluent Bit inside OpenSearch | Write to `logs-*` only | Role mapping to `log_writer` |
| Application in PostgreSQL | Its own database, not superuser | Database user |

No long-lived AWS key exists anywhere in the cluster.

### Encryption

| Data | In transit | At rest |
|------|-----------|---------|
| App to database | TLS 1.3 | Storage encryption on |
| Fluent Bit to OpenSearch | HTTPS, TLS 1.2 minimum | `encrypt_at_rest` on |
| OpenSearch node to node | `node_to_node_encryption` on | |
| Terraform state | HTTPS to S3 | `encrypt = true` |
| Ops host disk | | `encrypted = true` |
| **Client to load balancer** | **Plain HTTP. Not encrypted** | |

![Database encryption](../screenshots/15-database-rds.png)

### Containers

| Control | Effect |
|---------|--------|
| `USER 10001` in the image, `runAsNonRoot` in the pod | Not root |
| `allowPrivilegeEscalation: false` | Cannot gain root later |
| `readOnlyRootFilesystem: true` | Cannot modify its own files or drop tools |
| `capabilities.drop: ["ALL"]` | No special kernel permissions |
| Multi-stage build | No build tools in the image |
| `scan_on_push = true` | Known vulnerabilities reported by ECR |
| Immutable tags | An image cannot be silently replaced |

These settings meet the Kubernetes `restricted` Pod Security Standard.

### Host

- No SSH key and no open port; access through SSM, controlled by IAM and logged.
- `http_tokens = "required"` on the instance. This enforces **IMDSv2**. Every EC2 instance can ask a local address for its role's credentials. Version 2 requires a session token, which blocks a class of attack where an application is tricked into fetching that address on an attacker's behalf.
- SSH password and root login disabled by Ansible as a second layer.

### Operational guardrails

- `check_account` refuses to run in the wrong AWS account.
- A confirmation prompt before creating or destroying.
- `.gitignore` excludes state, logs and environment files.
- Screenshots have account ID, hostnames and IP addresses masked.

## What is missing

Knowing your gaps is part of security. These are real, and each has a known fix.

| Gap | Risk | Fix |
|-----|------|-----|
| The API has no authentication | Anyone with the URL can read and write incidents | API keys or OAuth/JWT; an ALB can authenticate with Cognito or OIDC |
| The load balancer serves plain HTTP | Traffic can be read or altered in transit | A certificate from AWS Certificate Manager and an HTTPS listener |
| No NetworkPolicy | Any pod can connect to any other pod | Default-deny per namespace, then allow only what is needed |
| Passwords in Terraform state and Kubernetes Secrets | Anyone who can read either has them | Secrets Manager with rotation, synced by External Secrets Operator |
| Kubernetes Secrets are only base64-encoded | Readable in `etcd` | EKS envelope encryption with a KMS key |
| The EKS API endpoint is public | Reachable from the internet (IAM still required) | Restrict to known IP ranges, or make it private |
| The OpenSearch resource policy allows any principal | Relies on the security group and FGAC only | Name specific IAM roles |
| The ops host is cluster admin | More access than it needs | A narrower access policy scoped to namespaces |
| `orphan_scan` reads one page of results | Could miss resources in a large account | Paginators |
| No audit logging | No record of who did what | EKS control plane logs, CloudTrail |
| No image signing or admission policy | Any image could be deployed | cosign plus Kyverno or OPA Gatekeeper |
| No WAF | No protection against common web attacks | AWS WAF on the ALB |

The first two matter most. While the platform is up, the API is open to the internet.

# Part B: Cost

## Core ideas

### You pay for existing, not only for use

Many resources bill by the hour whether or not a request ever arrives: the EKS control plane, NAT gateway, load balancer, database instance, nodes. An idle platform costs the same as a busy one. The only way to pay nothing is for the resource not to exist.

### The Free plan

Accounts created since July 2025 choose a Free or Paid plan. On the Free plan:

- You receive credits instead of a bill.
- The account **closes** when credits run out or the plan period ends, whichever is first.
- Some services and instance sizes are unavailable.
- Joining AWS Organizations converts the account to Paid and forfeits the credits.

So here, overspending does not produce a surprise invoice. It ends the account. That is why cost control in this project is a hard gate and not a report.

### Cost levers

| Lever | Effect |
|-------|--------|
| Turn it off | Saves 100%. The biggest lever |
| Right-size | Smallest instance that does the job |
| Fewer always-on components | One NAT gateway, one OpenSearch node |
| Stay in standard support | Avoid the sixfold EKS extended-support price |
| Retention | Delete old logs and images |
| Tags | Know what each resource belongs to |

## In this project

### What it costs per hour

| Item | Per hour (estimate) |
|------|---------------------|
| EKS control plane | $0.10 |
| 2 × m7i-flex.large nodes | ~$0.20 |
| NAT gateway | ~$0.056 |
| OpenSearch t3.small.search | ~$0.04 |
| Application Load Balancer | ~$0.024 |
| Ops host t3.small | ~$0.022 |
| RDS db.t4g.micro | ~$0.02 |
| Public IPv4 addresses | ~$0.015 |
| EBS storage | ~$0.01 |
| **Total** | **~$0.49** |

About $12 a day if left running. These figures come from published price lists and third-party guides. They have not been checked against an actual bill for this project. Verify in the Billing console.

Notice what dominates: the nodes and the control plane, then the NAT gateway. The database is one of the cheapest items.

### Decisions made for cost

| Decision | Saving | Trade-off |
|----------|--------|-----------|
| Destroy after every session | Most of the bill | About 30 minutes to start |
| One NAT gateway, not two | ~$0.056/h | No egress if that AZ fails |
| Single-node OpenSearch | Two fewer instances | Yellow health, no redundancy |
| Single-AZ RDS, no backups | About half the database cost | No failover, no recovery |
| Fluent Bit, not Logstash | Memory, so smaller nodes | Fewer transformations |
| `maxReplicas: 4`, node `max_size: 2` | Bounded spend | Saturates under heavy load |
| Two Terraform stacks | Images survive teardown for cents | Slightly more structure |
| ECR lifecycle keeps 5 images | Storage | Older versions are gone |
| ISM deletes logs after 3 days | Disk | Short history |
| Kubernetes 1.37 | Avoids $0.50/h extra | Must upgrade regularly |

Every cost decision is a reliability or convenience trade-off. Being able to name both sides is what interviewers look for.

### The guardrails

![Automations](../screenshots/06-automation.png)

- **Before:** `cost_guard.py` reports runway and blocks `up.sh` when credits fall to the reserve.
- **Before:** the vCPU quota check stops a deploy that would fail half-way.
- **After:** `orphan_scan.py` lists everything still billing in the region.
- **Always:** every resource carries `Project=incident-desk`, so its cost can be isolated.

The scan paid for itself before the project created anything: it found an unrelated `r6g.large.search` OpenSearch domain that had been left running.

## See it yourself

```bash
python automation/cost_guard.py
```

```bash
python automation/orphan_scan.py
```

Find every resource the project owns, by tag:

```bash
aws resourcegroupstaggingapi get-resources --region ap-south-1 --tag-filters Key=Project,Values=incident-desk --query "ResourceTagMappingList[].ResourceARN" --output text
```

See the image scan result:

```bash
aws ecr describe-images --repository-name incident-desk-api --region ap-south-1 --query "imageDetails[].[imageTags[0],imageScanStatus.status,imageScanFindingsSummary.findingSeverityCounts]"
```

Confirm a pod is not root:

```bash
kubectl -n app exec deploy/incident-desk-api -- id
```

Confirm the filesystem is read-only (this should fail):

```bash
kubectl -n app exec deploy/incident-desk-api -- touch /srv/test
```

## Common mistakes

- **Forgetting to destroy.** A weekend costs about $25 of a $150 budget.
- **Orphaned resources.** A load balancer, Elastic IP or EBS volume left behind bills forever. Scan after teardown.
- **Estimating cost and never checking the bill.**
- **Calling something secure because it is in a private subnet.** That is one layer.
- **Public and unauthenticated "just for the demo".** The URL gets scanned.
- **Screenshots with account IDs, hostnames or passwords.**
- **Wildcard permissions.** `Action: "*"` on `Resource: "*"` is not least privilege.

## Beyond this project

- **AWS Budgets and Cost Explorer.** Managed alerts and spending breakdowns. Cost Explorer is not enabled for IAM users on this account, which is why the script uses the Free Tier API.
- **Savings Plans and Reserved Instances.** Commit for one or three years for large discounts. Not available on the Free plan.
- **Spot instances and Graviton.** Cheaper compute. The RDS instance here already uses Graviton (ARM).
- **Kubecost and OpenCost.** Show cost per namespace or team inside a cluster.
- **FinOps.** The practice of making engineering teams accountable for cloud spend.
- **VPC endpoints.** Cut NAT data charges for traffic to AWS services.
- **AWS KMS.** Managed encryption keys you control and can audit.
- **GuardDuty, Security Hub, Inspector.** Threat detection, posture checks and vulnerability scanning.
- **CloudTrail.** A log of every AWS API call.
- **CIS benchmarks and `kube-bench`.** Checklists for hardening.
- **Supply-chain security.** SBOMs, image signing, dependency pinning.
- **Zero trust and service meshes.** Mutual TLS between every pair of services (Istio, Linkerd).
- **Threat modelling.** Asking, for each component, "what could go wrong, and who would do it?". STRIDE is a common framework.
- **Compliance frameworks.** SOC 2, ISO 27001, PCI DSS.

## Check yourself

1. List the layers protecting the database.
2. What is least privilege? Give the narrowest permission in this project.
3. Which connection in this project is not encrypted, and how would you fix it?
4. Name the two most serious security gaps and their fixes.
5. Why does an idle platform cost the same as a busy one?
6. What happens on the Free plan when credits run out? How does the project guard against it?
7. Give three cost decisions and the reliability trade-off of each.
8. What does IMDSv2 protect against?
9. Why scan for orphaned resources after `terraform destroy` succeeds?

## References

- IAM best practices: https://docs.aws.amazon.com/IAM/latest/UserGuide/best-practices.html
- Kubernetes security concepts: https://kubernetes.io/docs/concepts/security/
- Pod Security Standards: https://kubernetes.io/docs/concepts/security/pod-security-standards/
- Network policies: https://kubernetes.io/docs/concepts/services-networking/network-policies/
- EKS best practices guide (security section): https://docs.aws.amazon.com/eks/latest/best-practices/introduction.html
- External Secrets Operator: https://external-secrets.io/latest/
- AWS Secrets Manager: https://docs.aws.amazon.com/secretsmanager/latest/userguide/intro.html
- AWS Free plan rules: https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html
- AWS Budgets: https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html
- AWS Pricing Calculator: https://calculator.aws/
- AWS Well-Architected Framework: https://aws.amazon.com/architecture/well-architected/
