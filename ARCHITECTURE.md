# ADR-001: Incident Desk, an SRE platform on an AWS Free-plan account

**Status:** Accepted and implemented. Deployed and verified end to end on 2026-11-16
**Date:** 2026-11-16
**Deciders:** Abhishek

Related documents: [docs/TESTING.md](docs/TESTING.md) (how to test it), [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) (problems hit during the build), [docs/screenshots/README.md](docs/screenshots/README.md) (how the screenshots were made).

![Incident Desk AWS architecture](docs/screenshots/00-architecture.png)

## Context

Goal: one portfolio project that exercises Docker, Terraform, Ansible, Kubernetes, Helm, a database, Python, Python automations, and an EFK-style logging stack.

Constraints:

- The AWS account is on the Free plan. On 2026-11-16 it had $133.85 in credits and a plan end date of 2027-02-21.
- On the Free plan the account **closes** when credits run out or the plan ends, whichever comes first. Budget discipline is a hard requirement, so the platform must be cheap to destroy and recreate.
- New accounts have low EC2 vCPU quotas, and the Free plan hides some services.
- Region is `ap-south-1`.
- An earlier project (`aws-kubernetes-project`) already ran EKS with CloudFormation, raw manifests, a Node.js app and Prometheus/Grafana. This project had to add new skills, not repeat those.

## Decision

Build **Incident Desk**: an incident-tracking API (Python, FastAPI, PostgreSQL) on EKS, with logs shipped by Fluent Bit to Amazon OpenSearch Service, an Ansible-managed ops host, and Python automations. All AWS infrastructure is Terraform. One script creates everything and one destroys it.

### Architecture as built

The diagram at the top of this document is the reference picture. The text version below carries the same information for terminals and diffs.

```
 Developer laptop (Git Bash)
   scripts/up.sh ── terraform ─ docker build/push ─ helm ─ ansible (in a container)
        │
        ▼
 ┌─────────────────────────── VPC 10.20.0.0/16, ap-south-1a + 1b ───────────────────────────┐
 │                                                                                          │
 │  Public subnets:   ALB (created by the AWS Load Balancer Controller)    NAT gateway (1)   │
 │                      │                                                                   │
 │  Private subnets:    ▼                                                                   │
 │   ┌──────────────── EKS 1.37, 2 × m7i-flex.large ────────────────┐                       │
 │   │ ns app:      incident-desk-api Deployment (2 to 4 pods, HPA) │                       │
 │   │              pre-upgrade Job: alembic upgrade head           │──5432──► RDS          │
 │   │              post-upgrade Job: os_bootstrap.py               │          PostgreSQL 18│
 │   │ ns logging:  Fluent Bit DaemonSet (IRSA role, SigV4)         │          db.t4g.micro │
 │   │ kube-system: LB controller (IRSA), coredns, metrics-server   │                       │
 │   └──────────────────────────────┬───────────────────────────────┘                       │
 │                                  │ 443                                                   │
 │                                  ▼                                                       │
 │   OpenSearch Service domain (OpenSearch 2.19, t3.small.search, 1 node, 10 GB)            │
 │   fine-grained access control, ISM 3-day retention, Dashboards                           │
 │                                                                                          │
 │   Ops host: EC2 t3.small, AL2023, no public IP, no SSH key, no inbound rules.            │
 │   Reached only through SSM. Configured by Ansible. Has kubectl, helm, docker, psql.      │
 └──────────────────────────────────────────────────────────────────────────────────────────┘

 Outside the VPC: ECR (image repository), S3 (Terraform state and Ansible SSM file transfer)
```

Request path: client, ALB, pod IP (target type `ip`), FastAPI, RDS.
Log path: container stdout (JSON), Fluent Bit tail and Kubernetes filter, SigV4-signed bulk request, OpenSearch index `logs-YYYY.MM.DD`.

### How each tool is used

The last column links to the screenshot that shows the tool doing its job.

| Tool | What it does here | Evidence |
|------|-------------------|----------|
| Python | FastAPI service with JSON structured logging, SQLAlchemy models, Alembic migration, pytest suite, OpenSearch bootstrap script | [API calls](docs/screenshots/04-api.png), [API docs](docs/screenshots/20-api-docs.png) |
| Docker | Multi-stage, non-root image for the API. `docker-compose.yml` for local development with PostgreSQL. A second image is the Ansible control node, because Ansible does not run on native Windows | [up.sh run](docs/screenshots/12-up-finished.png) |
| Terraform | `terraform/bootstrap`: ECR repository (kept between sessions). `terraform/platform`: 48 resources covering VPC, EKS, node group, add-ons, OIDC provider, IRSA roles, RDS, OpenSearch, ops host, security groups. State in S3 with native lock files | [no drift](docs/screenshots/03-terraform.png) |
| Ansible | Configures the ops host over the SSM connection plugin: packages, Docker, kubectl, Helm, kubeconfig, SSH hardening, login banner, cluster access check. Dynamic `aws_ec2` inventory finds the host by tag | [idempotent rerun](docs/screenshots/10-ansible.png), [host over SSM](docs/screenshots/07-opshost-ssm.png) |
| Kubernetes | Deployment, Service, Ingress, HPA, PodDisruptionBudget, topology spread, hook Jobs, DaemonSet, IAM roles for service accounts, restricted security contexts | [nodes and pods](docs/screenshots/01-cluster.png), [HPA under load](docs/screenshots/08-hpa.png) |
| Helm | Own chart `helm/incident-desk` with two hooks (migration before upgrade, OpenSearch bootstrap after). Community charts for Fluent Bit and the AWS Load Balancer Controller | [releases](docs/screenshots/02-workloads.png) |
| Database | RDS PostgreSQL 18 in private subnets, reachable only from the node and ops-host security groups. Schema owned by Alembic | [schema](docs/screenshots/13-database-schema.png), [data](docs/screenshots/14-database-data.png), [TLS and RDS settings](docs/screenshots/15-database-rds.png) |
| Logging | Fluent Bit to Amazon OpenSearch Service to OpenSearch Dashboards. IAM-signed writes mapped to a least-privilege `log_writer` role. Index lifecycle policy deletes after 3 days | [app logs](docs/screenshots/21-dashboards-app-logs.png), [error query](docs/screenshots/22-dashboards-errors.png) |
| Python automations | `cost_guard.py`, `orphan_scan.py`, `os_bootstrap.py` (see below) | [cost guard and orphan scan](docs/screenshots/06-automation.png) |

### Python automations

| Script | Status | Purpose |
|--------|--------|---------|
| `automation/cost_guard.py` | Built | Reads the Free Tier API for remaining credits and plan end date, prints runway in hours. `up.sh` refuses to start when credits fall below the reserve |
| `automation/orphan_scan.py` | Built | Read-only scan of the region for anything still billing. `down.sh` runs it after destroy |
| `app/app/os_bootstrap.py` | Built | Runs in-cluster as a Helm hook: creates the `log_writer` role, maps the Fluent Bit IAM role to it, installs the retention policy. Idempotent |
| `db_backup.py` (pg_dump to S3 as a CronJob) | Planned | |
| `log_digest.py` (daily error summary from OpenSearch) | Planned | |

### Lifecycle scripts

| Script | Purpose |
|--------|---------|
| `scripts/up.sh` | Preflight (tools, account, vCPU quota, credits), Terraform bootstrap, image build and push, Terraform platform, Helm releases, Ansible, smoke test. About 30 minutes from nothing, about 4 minutes when infrastructure exists. Safe to rerun |
| `scripts/down.sh` | Removes Helm releases and waits for the ALB to go, then `terraform destroy`, then the orphan scan. `--all` also removes ECR |
| `scripts/ansible.sh` | Runs the playbook from the Ansible container |
| `scripts/dashboards.sh`, `scripts/dashboards.ps1` | Open OpenSearch Dashboards on `https://localhost:8443` through a proxy pod, with automatic reconnect |
| `k8s/psql-client.yaml` | Throwaway `psql` pod for database access, credentials from the app Secret |

## Verified behaviour

Measured on the live platform on 2026-11-16. Each row links to its screenshot.

| Check | Result | Screenshot |
|-------|--------|------------|
| One-command deploy | `scripts/up.sh` ends with `Platform is up.` | [12-up-finished](docs/screenshots/12-up-finished.png) |
| Cluster health | 2 nodes `Ready`, all pods `Running` | [01-cluster](docs/screenshots/01-cluster.png) |
| Infrastructure drift | 48 resources in state, plan reports `No changes` | [03-terraform](docs/screenshots/03-terraform.png) |
| API | Create, update, list; invalid input returns `422` | [04-api](docs/screenshots/04-api.png) |
| Database schema | `incidents` and `alembic_version` tables, revision `0001` | [13-database-schema](docs/screenshots/13-database-schema.png) |
| Database data and pools | Rows match the API; 5 pooled connections per API pod | [14-database-data](docs/screenshots/14-database-data.png) |
| Database security | TLS 1.3, not public, storage encrypted, non-superuser | [15-database-rds](docs/screenshots/15-database-rds.png) |
| Log pipeline | 214,846 application log records searchable with parsed fields | [21-dashboards-app-logs](docs/screenshots/21-dashboards-app-logs.png) |
| Error search | `app.status >= 400` returns the failed requests | [22-dashboards-errors](docs/screenshots/22-dashboards-errors.png) |
| Autoscaling | 2 to 4 replicas under load, CPU peaking at 649% of request | [08-hpa](docs/screenshots/08-hpa.png) |
| Pod failure | Replacement pod in about 20 seconds; one `502` in 12 requests | [09-pod-kill](docs/screenshots/09-pod-kill.png) |
| Ansible idempotency | Rerun: `ok=11 changed=0 failed=0` | [10-ansible](docs/screenshots/10-ansible.png) |
| Ops host exposure | No public IP, no SSH key, no inbound rules, SSM `Online` | [05-opshost-security](docs/screenshots/05-opshost-security.png) |
| Cost guardrails | Credit runway and region-wide billing scan | [06-automation](docs/screenshots/06-automation.png) |
| Debugging record | Failed migration Job and its fix | [11-debug-migration](docs/screenshots/11-debug-migration.png) |

## Free-plan and new-account findings

All confirmed by creating the resource in this account on 2026-11-16.

| Resource | Result |
|----------|--------|
| EKS 1.37, managed node group, `m7i-flex.large` | Works. Draws credits |
| NAT gateway, ALB, ECR, EBS gp3, S3, SSM | Works |
| EC2 `t3.small` | Works |
| RDS PostgreSQL 18, `db.t4g.micro`, single-AZ | Works |
| Amazon OpenSearch Service, `t3.small.search`, VPC domain with fine-grained access control | Works |
| EC2 vCPU quota ("Running On-Demand Standard instances") | 8. The design uses 6, and scales to 6 at most |
| AWS Organizations, Control Tower | Not used. Joining either converts the account to Paid and forfeits the credits |

## Cost model (ap-south-1, estimates)

| Item | Per hour |
|------|----------|
| EKS control plane | $0.10 |
| 2 × m7i-flex.large | ~$0.20 |
| NAT gateway | ~$0.056 |
| ALB | ~$0.024 |
| RDS db.t4g.micro | ~$0.02 |
| OpenSearch t3.small.search + 10 GB | ~$0.04 |
| Ops host t3.small | ~$0.022 |
| Public IPv4 addresses | ~$0.015 |
| EBS (about 80 GB gp3) | ~$0.01 |
| **Total** | **~$0.49** |

- Left running: about $12 a day.
- With $133.85 and a $20 reserve: about 232 hours, or 58 four-hour sessions.
- Between sessions only ECR images and state files remain, which cost cents per month.

These rates come from third-party pricing guides and have not been checked against an actual bill for this project. Check the Billing console after the first few sessions. Keep the cluster on a Kubernetes version in standard support; extended support raises the control plane to $0.60 an hour.

## Options considered

### Option A: EKS, Fluent Bit, Amazon OpenSearch Service, RDS (chosen)

| Dimension | Assessment |
|-----------|------------|
| Complexity | Medium |
| Cost | ~$0.49/h while up |
| Scalability | Enough for a demo; the domain is single-node |
| Familiarity | EKS, VPC, ECR known; RDS, OpenSearch, Helm chart authoring, Ansible new |

**Pros:** every tool has a real job; no search cluster competing for node memory; IAM-authenticated log shipping; one-command teardown.
**Cons:** domain creation makes a cold start take about 30 minutes; about $0.04/h more than self-hosting.

### Option B: self-hosted Elasticsearch and Kibana in the cluster

| Dimension | Assessment |
|-----------|------------|
| Complexity | Medium to high |
| Cost | ~$0.45/h |
| Scalability | Limited by node memory |
| Familiarity | New |

**Pros:** no dependency on Free-plan service availability; teaches StatefulSets and Elasticsearch operations.
**Cons:** about 4 GiB of the 16 GiB node memory; needs the EBS CSI add-on and an operator.

### Option C: k3s on EC2 installed by Ansible, no EKS

| Dimension | Assessment |
|-----------|------------|
| Complexity | Medium |
| Cost | ~$0.15/h |
| Scalability | Low |
| Familiarity | New |

**Pros:** credits last three times longer.
**Cons:** drops EKS. Kept as the fallback if credits fall below about $40.

## Trade-off analysis

- **Managed OpenSearch over in-cluster Elasticsearch:** trades a small hourly cost and a slower cold start for free node memory and managed-service skills (VPC domain, fine-grained access control, SigV4, ISM).
- **Fluent Bit over Logstash:** about 50 MiB per node against a JVM, and a native OpenSearch output with AWS auth.
- **IRSA over EKS Pod Identity:** Fluent Bit and the Load Balancer Controller both have long-standing support for web-identity credentials. Pod Identity support in Fluent Bit was not something I could confirm, so the proven path was chosen.
- **Fine-grained access control with an open resource policy inside the VPC:** the security group limits who can connect; roles inside the domain limit what each identity can do. Fluent Bit can write only to `logs-*`.
- **Helm hook Jobs over init containers:** the migration runs once per release instead of once per pod, and a failed migration stops the rollout before any new pod starts.
- **Ops host on SSM only:** no SSH key to manage, no inbound port, every session is logged by AWS.
- **RDS over in-cluster PostgreSQL:** about $0.02 an hour more for a Terraform-managed database with network isolation. Data is disposable and rebuilt by migrations.
- **Ephemeral platform over always-on:** the only way the credits cover a multi-week project. It also forces the automation to be reliable.
- **Two Terraform stacks:** images survive teardown, so a restart does not depend on rebuilding history.
- **Helm run by the script, not by Terraform:** keeps the destroy order explicit. The ALB is created by a controller inside the cluster, so it must be deleted before Terraform removes the VPC.

## Consequences

- Easier: tearing down to zero, reproducing the environment, explaining each tool's job.
- Harder: Dashboards objects are lost on every teardown until they are exported and stored as code.
- Revisit: switch to Option C if remaining credits fall below about $40.

## Known limitations

| Limitation | Evidence | Fix |
|------------|----------|-----|
| One failed request when a pod is deleted | Pod-kill test returned `502` once ([screenshot](docs/screenshots/09-pod-kill.png)) | Add a `preStop` sleep and pod readiness gates so the ALB deregisters the target before the container stops |
| OpenSearch cluster health is yellow | `_cluster/health` reports `yellow` | Expected with one node. Set `number_of_replicas: 0` in an index template |
| API is public HTTP with no authentication | ALB listens on port 80 | Add an ACM certificate and HTTPS listener, then authentication |
| Passwords are in Terraform state and Kubernetes Secrets | `random_password` resources | Move to Secrets Manager with External Secrets Operator |
| No NetworkPolicy | Not implemented | Add default-deny in `app` with explicit egress to RDS and DNS |
| No CI/CD | Deploys run from a laptop | GitHub Actions with OIDC: test, build, push, `helm upgrade` |
| No metrics or alerting | Logs only | Prometheus and Grafana, or CloudWatch Container Insights |
| `scripts/down.sh` not yet exercised | Never run | Watch the first run and check the orphan scan |
| `terraform plan` shows whether infrastructure drifted, but Helm state is separate | Two tools own two layers | Acceptable at this size |

## Repository layout

```
ARCHITECTURE.md
docker-compose.yml          local development: API + PostgreSQL
app/
  Dockerfile                multi-stage, non-root
  alembic.ini, migrations/  schema migrations
  app/main.py               FastAPI routes and JSON logging
  app/db.py                 SQLAlchemy model and session
  app/os_bootstrap.py       OpenSearch role mapping and retention policy
  tests/test_api.py
terraform/
  bootstrap/                ECR
  platform/                 vpc, eks, irsa, rds, opensearch, opshost, outputs
ansible/
  Dockerfile                control node image
  inventory/aws_ec2.yml     dynamic inventory
  playbook.yml
helm/
  incident-desk/            application chart
  values/fluent-bit.yaml
k8s/psql-client.yaml        throwaway psql pod for database access
automation/                 cost_guard.py, orphan_scan.py
scripts/                    up.sh, down.sh, ansible.sh, dashboards.sh, dashboards.ps1, lib.sh
tools/screenshots/          capture.sh, render.py, diagram.html, icons
docs/                       TESTING.md, TROUBLESHOOTING.md, screenshots/
```

## Action items

1. [x] Preflight checks: vCPU quota, credits, plan end date (automated in `up.sh`).
2. [x] App: FastAPI, Alembic, pytest, JSON logging, Dockerfile, docker-compose.
3. [x] Terraform `bootstrap` and `platform`.
4. [x] Ansible playbook for the ops host over SSM.
5. [x] Helm chart with migration hook, ALB ingress, HPA, PDB.
6. [x] Logging: Fluent Bit with IRSA, role mapping, retention policy.
7. [x] `up.sh`, `down.sh`, `cost_guard.py`, `orphan_scan.py`.
8. [ ] Run `down.sh` once and confirm a clean orphan scan.
9. [ ] Graceful pod shutdown (fix the 502 on pod deletion).
10. [ ] Billing budget with alerts.
11. [ ] Dashboards saved objects exported as code.
12. [ ] NetworkPolicy, HTTPS, GitHub Actions, `db_backup.py`, `log_digest.py`.

## Sources

- AWS Billing docs, Free plan versus Paid plan: https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html
- RDS Free Tier classes: https://aws.amazon.com/rds/free/
- Free-plan hands-on test (Classmethod): https://dev.classmethod.jp/en/articles/try-new-aws-free-tier-2025/
- EKS quotas: https://aws.github.io/aws-eks-best-practices/scalability/docs/quotas/
- EKS pricing breakdown: https://squareops.com/blog/eks-pricing/
- AWS cost line items 2026: https://computingforgeeks.com/aws-costs-explained-real-numbers/
