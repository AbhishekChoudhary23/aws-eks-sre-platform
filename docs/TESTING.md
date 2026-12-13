# Testing guide: Incident Desk

Step-by-step checks for the running platform, and what you can do with it. Run everything from the project root in Git Bash.

Every command here was run against the live setup on 2026-11-16 unless marked "not run".

> The platform costs about $0.49 an hour while it is up. Run `scripts/down.sh` when you finish.

## 0. Setup for the session

```bash
export MSYS_NO_PATHCONV=1
```

```bash
aws eks update-kubeconfig --name incident-desk-eks --region ap-south-1
```

```bash
ALB="http://$(kubectl -n app get ingress incident-desk-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')"; echo $ALB
```

`MSYS_NO_PATHCONV=1` stops Git Bash from rewriting arguments that start with `/`.

## 1. Infrastructure (Terraform)

| Step | Command | Expect |
|------|---------|--------|
| 1.1 No drift | `terraform -chdir=terraform/platform plan -lock=false` | `No changes.` |
| 1.2 Outputs | `terraform -chdir=terraform/platform output` | cluster name, endpoints, instance ID; passwords shown as `<sensitive>` |
| 1.3 State location | `aws s3 ls s3://<state-bucket>/incident-desk/` | `bootstrap.tfstate`, `platform.tfstate` |
| 1.4 Credits | `python automation/cost_guard.py` | remaining credits and runway in hours |
| 1.5 What is billing | `python automation/orphan_scan.py` | lists every billable resource in the region; exit code 1 while the platform is up |

## 2. Kubernetes cluster

| Step | Command | Expect |
|------|---------|--------|
| 2.1 Nodes | `kubectl get nodes -o wide` | 2 nodes `Ready`, v1.37, private IPs in `10.20.10.x` and `10.20.11.x` |
| 2.2 All pods | `kubectl get pods -A` | everything `Running` |
| 2.3 Usage | `kubectl top nodes` and `kubectl top pods -n app` | node CPU under 5%, API pods about 60Mi each |
| 2.4 Helm releases | `helm list -A` | `incident-desk`, `fluent-bit`, `aws-load-balancer-controller`, all `deployed` |
| 2.5 Add-ons | `aws eks list-addons --cluster-name incident-desk-eks --region ap-south-1` | `vpc-cni`, `kube-proxy`, `coredns`, `metrics-server` |
| 2.6 Ingress | `kubectl -n app get ingress,hpa,pdb` | ALB hostname, HPA `2/4`, PDB present |

## 3. Application API

Interactive docs: open `$ALB/docs` in a browser. You can call every endpoint from that page.

```bash
curl -s $ALB/healthz
```

```bash
curl -s $ALB/readyz
```

`/readyz` runs `SELECT 1` on RDS, so `{"status":"ready"}` proves the database path.

Create an incident:

```bash
curl -s -X POST $ALB/api/incidents -H 'content-type: application/json' -d '{"title":"Checkout latency high","severity":"sev2","description":"p99 above 2s"}'
```

List incidents:

```bash
curl -s $ALB/api/incidents
```

Change status (use the `id` from the create call; allowed values are `open`, `mitigated`, `resolved`):

```bash
curl -s -X PATCH $ALB/api/incidents/1 -H 'content-type: application/json' -d '{"status":"mitigated"}'
```

Negative tests:

| Command | Expect |
|---------|--------|
| `curl -s -o /dev/null -w '%{http_code}\n' -X POST $ALB/api/incidents -H 'content-type: application/json' -d '{"title":"x","severity":"sev9"}'` | `422` (invalid severity) |
| `curl -s -o /dev/null -w '%{http_code}\n' -X PATCH $ALB/api/incidents/9999 -H 'content-type: application/json' -d '{"status":"resolved"}'` | `404` |

These two also produce 4xx log lines, useful for section 5.

## 4. Database (RDS PostgreSQL)

The database is in private subnets and accepts connections only from the cluster nodes and the ops host. The simplest way in is a `psql` client pod inside the cluster. It reads the host, user and password from the same Secret the API uses, so you never type a password.

All commands in this section work the same in Git Bash and PowerShell. Screenshots: `docs/screenshots/13-database-schema.png`, `14-database-data.png`, `15-database-rds.png`.

### 4.1 Start the client pod

```bash
kubectl apply -f k8s/psql-client.yaml
```

```bash
kubectl -n app wait --for=condition=Ready pod/psql --timeout=120s
```

### 4.2 Interactive shell

```bash
kubectl -n app exec -it psql -- psql
```

Useful commands at the `incidents=>` prompt:

| Command | Shows |
|---------|-------|
| `\conninfo` | database, user, host, port, TLS version |
| `\l` | databases |
| `\dt` | tables: `incidents`, `alembic_version` |
| `\d incidents` | columns, types, defaults, primary key |
| `\di` | indexes |
| `\du` | roles |
| `\x` | toggle expanded output (one field per line) |
| `\timing` | show how long each query takes |
| `\q` | quit |

### 4.3 One-off queries (no interactive shell)

Schema and migration state:

```bash
kubectl -n app exec psql -- psql -c "\dt"
```

```bash
kubectl -n app exec psql -- psql -c "\d incidents"
```

```bash
kubectl -n app exec psql -- psql -c "select * from alembic_version;"
```

Expect `0001`, the revision in `app/migrations/versions/`.

Data:

```bash
kubectl -n app exec psql -- psql -c "select id, severity, status, title, created_at from incidents order by id;"
```

```bash
kubectl -n app exec psql -- psql -c "select severity, status, count(*) from incidents group by 1,2 order by 1,2;"
```

```bash
kubectl -n app exec psql -- psql -c "select * from incidents where status = 'open' order by severity;"
```

Server state:

```bash
kubectl -n app exec psql -- psql -c "select version();"
```

```bash
kubectl -n app exec psql -- psql -c "select usename, client_addr, state, count(*) from pg_stat_activity where datname='incidents' group by 1,2,3 order by 4 desc;"
```

This shows each API pod's connection pool: 5 idle connections per pod, listed by pod IP.

```bash
kubectl -n app exec psql -- psql -c "select pg_size_pretty(pg_database_size('incidents'));"
```

Connection security:

```bash
kubectl -n app exec psql -- psql -c "\conninfo"
```

Expect `SSL Connection | true`, `SSL Protocol | TLSv1.3`, `Superuser | off`.

### 4.4 Prove the API and the database agree

Create an incident through the API, then read it straight from the table:

```bash
curl -s -X POST $ALB/api/incidents -H 'content-type: application/json' -d '{"title":"DB check","severity":"sev4"}'
```

```bash
kubectl -n app exec psql -- psql -c "select id, title, severity, status from incidents order by id desc limit 1;"
```

Change the row in SQL and read it back through the API:

```bash
kubectl -n app exec psql -- psql -c "update incidents set status='resolved' where title='DB check';"
```

```bash
curl -s $ALB/api/incidents
```

This pair was not run during setup. The read queries in 4.3 were.

### 4.5 RDS settings from the AWS side

```bash
aws rds describe-db-instances --db-instance-identifier incident-desk-db --region ap-south-1 --query "DBInstances[0].{Engine:Engine,Version:EngineVersion,Class:DBInstanceClass,Status:DBInstanceStatus,Public:PubliclyAccessible,Encrypted:StorageEncrypted,MultiAZ:MultiAZ}" --output table
```

Expect `Public False`, `Encrypted True`, `db.t4g.micro`, version `18.3`.

### 4.6 Other ways in

- **From the ops host:** `psql` is installed there by Ansible. It needs an SSM shell (section 6) and the password from `terraform -chdir=terraform/platform output -raw db_password`. Not run during setup.
- **Migration evidence:** `helm -n app history incident-desk` shows one revision per deploy. Each ran the `alembic upgrade head` hook first.

### 4.7 Remove the client pod

```bash
kubectl delete -f k8s/psql-client.yaml
```

## 5. Logging (Fluent Bit to OpenSearch)

### 5.1 Shipper health

```bash
kubectl -n logging get pods -o wide
```

One `fluent-bit` pod per node.

```bash
kubectl -n logging logs ds/fluent-bit --since=5m | grep -ci '\[error\]'
```

Expect `0`.

### 5.2 OpenSearch Dashboards

```bash
bash scripts/dashboards.sh
```

Leave it running. Open `https://localhost:8443/_dashboards`, accept the certificate warning, and sign in as `admin` with the password from `terraform -chdir=terraform/platform output -raw opensearch_password`. Choose the **Global** tenant if asked.

First-time setup in Dashboards:

1. Menu, **Dashboards Management**, **Index patterns**, **Create index pattern**.
2. Pattern `logs-*`, time field `@timestamp`, create.
3. Menu, **Discover**. Set the time range to "Last 1 hour".

Queries to try in Discover (DQL):

| Query | Shows |
|-------|-------|
| `kubernetes.namespace_name:app` | all application logs |
| `app.msg:"incident created"` | one line per created incident, with `app.incident_id` and `app.severity` |
| `app.msg:request and app.status >= 400` | failed requests (run the negative tests first) |
| `app.msg:request and app.duration_ms > 50` | slow requests |
| `kubernetes.namespace_name:kube-system` | platform component logs |

Add columns `app.method`, `app.path`, `app.status`, `app.duration_ms` for a readable table.

Things to build for practice: a bar chart of `app.status` over time, a pie chart of `app.severity`, a dashboard combining both.

### 5.3 API checks through the same tunnel

With `scripts/dashboards.sh` running, in a second terminal:

```bash
PW=$(terraform -chdir=terraform/platform output -raw opensearch_password | tr -d '\r')
```

| Command | Expect |
|---------|--------|
| `curl -sk -u "admin:$PW" https://localhost:8443/_cluster/health` | `"status":"yellow"`. Yellow is expected: one node cannot hold replica shards |
| `curl -sk -u "admin:$PW" "https://localhost:8443/_cat/indices/logs-*?v"` | one `logs-YYYY.MM.DD` index per day |
| `curl -sk -u "admin:$PW" https://localhost:8443/_plugins/_ism/policies/logs-retention` | the 3-day delete policy |
| `curl -sk -u "admin:$PW" https://localhost:8443/_plugins/_security/api/rolesmapping/log_writer` | the Fluent Bit IAM role ARN under `backend_roles` |

The last two prove the bootstrap Job (`app/app/os_bootstrap.py`) did its work.

## 6. Ops host (Ansible and SSM)

Run a command on the host without a shell (works with no extra software):

```bash
OPS=$(terraform -chdir=terraform/platform output -raw ops_instance_id | tr -d '\r')
```

```bash
CID=$(aws ssm send-command --region ap-south-1 --instance-ids $OPS --document-name AWS-RunShellScript --parameters 'commands=["cat /etc/motd","docker --version","helm version --short","sudo -u ec2-user kubectl get nodes"]' --query Command.CommandId --output text | tr -d '\r')
```

```bash
aws ssm get-command-invocation --region ap-south-1 --command-id $CID --instance-id $OPS --query StandardOutputContent --output text
```

Expect the Ansible banner, Docker and Helm versions, and both nodes `Ready`.

Interactive shell (needs the AWS Session Manager plugin installed on Windows; not run during setup):

```bash
aws ssm start-session --target $OPS --region ap-south-1
```

Idempotency test for Ansible:

```bash
scripts/ansible.sh
```

A second run should end with `changed=0` or close to it. The first run reported `ok=14 changed=10 failed=0`.

Checks that prove the security posture:

| Command | Expect |
|---------|--------|
| `aws ec2 describe-instances --instance-ids $OPS --region ap-south-1 --query 'Reservations[0].Instances[0].[PublicIpAddress,KeyName]'` | `null, null`: no public IP, no SSH key |
| `aws ec2 describe-security-groups --region ap-south-1 --filters Name=group-name,Values=incident-desk-ops-host --query 'SecurityGroups[0].IpPermissions'` | `[]`: no inbound rules |

## 7. Resilience tests

### 7.1 Autoscaling

Terminal 1:

```bash
kubectl -n app get hpa incident-desk-api -w
```

Terminal 2:

```bash
kubectl -n app run load --image=busybox --restart=Never -- sh -c 'for i in 1 2 3 4 5 6 7 8; do (while true; do wget -q -O- http://incident-desk-api/api/incidents >/dev/null; done) & done; sleep 200'
```

Measured result: CPU reached 644% of request and the HPA went from 2 to 4 replicas within 60 seconds. Clean up, then watch it scale back to 2 after about 5 minutes:

```bash
kubectl -n app delete pod load --now
```

### 7.2 Pod failure

```bash
kubectl -n app delete pod $(kubectl -n app get pods -l app.kubernetes.io/name=incident-desk -o jsonpath='{.items[0].metadata.name}') --wait=false; for i in $(seq 1 10); do curl -s -o /dev/null -m 5 -w '%{http_code} ' $ALB/api/incidents; sleep 1; done; echo
```

Measured result: `502 200 200 200 200 200 200 200 200 200`. The replacement pod appears in seconds, but one request failed because the ALB still held the deleted pod as a target. This is a known gap; see "Known limitations" in `ARCHITECTURE.md`.

### 7.3 Rolling deploy

```bash
scripts/up.sh -y --skip-ansible
```

Builds a new image tag, runs the migration hook, and rolls the Deployment. Watch with `kubectl -n app rollout status deploy/incident-desk-api`. Takes about 4 minutes when the infrastructure already exists.

### 7.4 Rollback

```bash
helm -n app history incident-desk
```

```bash
helm -n app rollback incident-desk
```

Not run during setup.

### 7.5 Node drain (not run during setup)

```bash
kubectl drain $(kubectl get nodes -o jsonpath='{.items[0].metadata.name}') --ignore-daemonsets --delete-emptydir-data
```

The PodDisruptionBudget allows one API pod down at a time. Undo with `kubectl uncordon <node>`.

## 8. Local development (no AWS cost)

```bash
docker compose up --build
```

API on `http://localhost:8000/docs`, backed by a local PostgreSQL container. Stop with `docker compose down -v`. Not run during setup; the image and the migration were each tested separately.

Unit tests:

```bash
cd app && .venv/Scripts/python -m pytest -q
```

Expect `3 passed`.

## 9. Teardown

```bash
scripts/down.sh
```

Expected order: Helm releases removed, wait for the ALB to disappear, `terraform destroy` of 48 resources, then `orphan_scan.py` lists what is left in the region. Add `--all` to delete the ECR repository too.

`down.sh` has not been run yet. Watch the first run, and afterwards confirm with:

```bash
python automation/orphan_scan.py
```

The scan covers the whole region, so it will keep reporting the unrelated `obs-testing` OpenSearch domain until that is deleted.

## What you can do with this setup

- Practise `kubectl` debugging on a real EKS cluster: logs, exec, describe, events, top.
- Build OpenSearch dashboards and saved searches from structured application logs.
- Change the app, add a migration under `app/migrations/versions/`, and ship it with one command.
- Break things on purpose (kill pods, drain a node, bad image tag, wrong DB password in the secret) and trace the failure through events and logs.
- Extend the Ansible playbook and rerun it to see idempotency.
- Change Terraform (node size, add a subnet) and read the plan before applying.
- Rehearse the full create and destroy cycle until it is boring.
