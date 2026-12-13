# Incident Desk learning guide

A chapter-by-chapter course built from this project. It assumes you are new to every tool here. Each chapter explains the idea first, then shows where this project uses it, then tells you how to see it working.

## How to use this guide

1. Read the chapters in order the first time. Later chapters lean on earlier ones.
2. Keep the project open next to the guide. Every chapter names the exact file to look at.
3. Bring the platform up (`scripts/up.sh`) for the chapters marked "needs the platform". It costs about $0.49 an hour, so read the chapter first, then start the platform, do the exercises, and run `scripts/down.sh`.
4. Answer the "Check yourself" questions out loud. If you cannot explain it without notes, read the section again.

## Chapters

| # | Chapter | You will understand | Needs the platform |
|---|---------|---------------------|--------------------|
| 1 | [The big picture](01-big-picture.md) | What SRE is, what this project is, how a request and a log line travel | No |
| 2 | [AWS foundations and networking](02-aws-networking.md) | Regions, VPC, subnets, gateways, security groups, IAM | No |
| 3 | [The Python application](03-python-application.md) | FastAPI, validation, database access, structured logs, tests | No |
| 4 | [Docker](04-docker.md) | Images, containers, multi-stage builds, registries | No |
| 5 | [Terraform](05-terraform.md) | Infrastructure as code, state, plan and apply | Optional |
| 6 | [Kubernetes](06-kubernetes.md) | Pods, Deployments, Services, probes, autoscaling | Yes |
| 7 | [Amazon EKS](07-eks.md) | Managed Kubernetes, node groups, IAM for pods, load balancers | Yes |
| 8 | [Helm](08-helm.md) | Charts, templates, values, hooks, rollbacks | Yes |
| 9 | [The database](09-database.md) | RDS, PostgreSQL, SQL, migrations, connection pools | Yes |
| 10 | [Logging and observability](10-logging.md) | Structured logs, Fluent Bit, OpenSearch, Dashboards | Yes |
| 11 | [Ansible](11-ansible.md) | Configuration management, playbooks, idempotency, SSM | Yes |
| 12 | [Automation and scripting](12-automation.md) | Bash orchestration, boto3, guardrails, CI/CD | No |
| 13 | [Reliability and debugging](13-reliability.md) | SLOs, failure testing, the 502, a debugging method | Yes |
| 14 | [Security and cost](14-security-and-cost.md) | Least privilege, network isolation, secrets, budgets | No |
| 15 | [References and study plan](15-references.md) | Every resource in one place, a four-week plan | No |

Each chapter ends with a section called **Beyond this project**. Those sections cover related topics the project does not use yet. They make up roughly a quarter of the guide and are the things interviewers ask about next.

## The project in one picture

![Architecture](../screenshots/00-architecture.png)

## Chapter layout

Every chapter follows the same order:

- **Why it exists**: the problem the tool solves, in plain words.
- **Core ideas**: the concepts, each with a small analogy.
- **In this project**: the real files and the real code.
- **See it yourself**: commands to run and the screenshot of what you should see.
- **Common mistakes**: things that went wrong here or commonly go wrong.
- **Beyond this project**: the extra topics.
- **Check yourself**: questions to answer without notes.
- **References**: where to learn more.

## Glossary

| Term | Meaning |
|------|---------|
| ALB | Application Load Balancer. Receives HTTP requests from the internet and forwards them to pods |
| AZ | Availability Zone. One or more data centres inside an AWS region |
| CIDR | A way to write a range of IP addresses, such as `10.20.0.0/16` |
| Container | A running process packaged with everything it needs, isolated from the host |
| Control plane | The brain of a Kubernetes cluster: API server, scheduler, controllers |
| DaemonSet | A Kubernetes object that runs one pod on every node |
| Deployment | A Kubernetes object that keeps a set number of identical pods running |
| ECR | Elastic Container Registry. Where Docker images are stored in AWS |
| EKS | Elastic Kubernetes Service. AWS runs the Kubernetes control plane for you |
| HPA | Horizontal Pod Autoscaler. Adds or removes pods based on load |
| IaC | Infrastructure as Code. Describing servers and networks in text files |
| IAM | Identity and Access Management. Who can do what in AWS |
| Idempotent | Safe to run many times; the result is the same as running it once |
| Image | A read-only package a container is started from |
| Ingress | A Kubernetes object that describes how outside HTTP traffic reaches a Service |
| IRSA | IAM Roles for Service Accounts. Gives one pod its own AWS permissions |
| Manifest | A YAML file describing a Kubernetes object |
| Migration | A versioned script that changes a database schema |
| NAT gateway | Lets machines in private subnets reach the internet without being reachable from it |
| Node | A machine (here an EC2 instance) that runs pods |
| Pod | The smallest unit Kubernetes runs: one or more containers sharing a network address |
| RDS | Relational Database Service. AWS runs the database server for you |
| Security group | A firewall attached to an AWS resource |
| SigV4 | The method AWS uses to sign requests so it knows who sent them |
| SLO | Service Level Objective. A target for reliability, such as "99% of requests succeed" |
| SSM | AWS Systems Manager. Used here to run commands on a server without SSH |
| State | Terraform's record of what it created |
| Subnet | A slice of a VPC's address range, placed in one AZ |
| VPC | Virtual Private Cloud. Your own private network inside AWS |

## Related documents

- [ARCHITECTURE.md](../../ARCHITECTURE.md): the design decisions and trade-offs.
- [TESTING.md](../TESTING.md): every test command.
- [TROUBLESHOOTING.md](../TROUBLESHOOTING.md): every problem hit during the build and how it was debugged.
- [INTERVIEW.md](../INTERVIEW.md): how to present this project in an interview.
