# AWS EKS SRE Platform

A production-style platform on AWS, built and torn down with one command each. It runs a small incident-tracking API (Python, FastAPI, PostgreSQL) on Amazon EKS, ships structured logs through Fluent Bit to Amazon OpenSearch, and manages a private ops host with Ansible over AWS Systems Manager. All 50 AWS resources are defined in Terraform.

![Architecture](docs/screenshots/00-architecture.png)

## What it shows

| Area | Implementation |
|------|----------------|
| Infrastructure as code | Terraform: VPC across two AZs, EKS 1.37, RDS PostgreSQL 18, OpenSearch, EC2 ops host, IAM roles for service accounts. Remote state in S3 with native locking |
| Containers | Multi-stage, non-root Docker image in ECR with immutable tags and scan-on-push |
| Kubernetes | Deployment with liveness and readiness probes, HPA, PodDisruptionBudget, topology spread, restricted security context |
| Releases | Own Helm chart. Database migration runs as a pre-upgrade hook, so new code never starts against an old schema |
| Database | RDS in private subnets, TLS, encrypted storage, schema managed by Alembic |
| Logging | JSON logs, Fluent Bit DaemonSet, SigV4-signed writes to OpenSearch through an IRSA role, least-privilege role mapping, 3-day retention policy |
| Configuration management | Ansible with dynamic EC2 inventory and the SSM connection plugin. The host has no SSH key, no public IP and no inbound rules |
| Automation | `up.sh` with preflight checks (account, vCPU quota, remaining credits) and an end-to-end smoke test. `down.sh` removes the load balancer first, destroys, then scans the region for anything still billing |
| Reliability testing | Load test (HPA scaled 2 to 4 pods) and a pod-kill test under traffic that exposed a load-balancer drain race |

## Results

| Test | Result |
|------|--------|
| Deploy from nothing | About 30 minutes; redeploy about 4 |
| Autoscaling | CPU reached 649% of request; 2 to 4 replicas |
| Pod failure under traffic | One `502` in 12 requests: pod shutdown races ALB deregistration. Fix designed, not yet applied |
| Ansible rerun | `changed=0` (idempotent) |
| Infrastructure drift | `terraform plan`: no changes |

## Repository layout

```
app/                FastAPI service, Alembic migrations, tests, Dockerfile
terraform/
  bootstrap/        ECR repository (kept between sessions)
  platform/         VPC, EKS, IRSA, RDS, OpenSearch, ops host
helm/
  incident-desk/    application chart with migration and OpenSearch bootstrap hooks
  values/           Fluent Bit values
ansible/            control-node image, dynamic inventory, playbook
automation/         cost_guard.py, orphan_scan.py
scripts/            up.sh, down.sh, ansible.sh, dashboards.sh, dashboards.ps1
k8s/                psql client pod for database access
tools/screenshots/  diagram source and screenshot renderer
docs/               testing guide, troubleshooting log, screenshots
docker-compose.yml  local development: API and PostgreSQL
```

## Run it

Needs: AWS CLI, Terraform 1.10+, Docker, Helm, kubectl, Python 3.12, Bash (Git Bash works on Windows), and an S3 bucket for Terraform state.

```bash
cp scripts/config.env.example scripts/config.env
```

Set `STATE_BUCKET` and `EXPECTED_ACCOUNT` in `scripts/config.env`. That file is git-ignored.

```bash
scripts/up.sh
```

```bash
scripts/down.sh
```

The platform costs about $0.49 an hour while it is up (estimated from list prices). Run `down.sh` when you finish.

Local development with no AWS cost:

```bash
docker compose up --build
```

## Documentation

- [ARCHITECTURE.md](ARCHITECTURE.md): design decisions, trade-offs, cost model and known limitations.
- [docs/TESTING.md](docs/TESTING.md): step-by-step commands to exercise every part of the platform.
- [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md): fourteen problems hit during the build and how each was debugged.
- [docs/screenshots/README.md](docs/screenshots/README.md): what each screenshot shows and how it was made.

## Known gaps

The API has no authentication and the load balancer serves plain HTTP. Secrets live in Terraform state and Kubernetes Secrets. There are no NetworkPolicies, metrics or CI/CD pipeline yet. Full list in [ARCHITECTURE.md](ARCHITECTURE.md#known-limitations).
