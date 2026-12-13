# Screenshots

Captured from the live platform on 2026-11-16.

## How these were made

- **Architecture diagram** (`00`): drawn in `tools/screenshots/diagram.html` with AWS and Kubernetes icons, rendered to PNG.
- **Terminal images** (`01` to `15`): the commands were run against the live platform by `tools/screenshots/capture.sh`, the output was saved as text in `tools/screenshots/captures/`, and each file was rendered in a terminal-style frame. The text is the real output. The window frame and colours are added by the renderer. They are not photographs of a terminal window.
- **Browser images** (`20` to `22`): real pages, captured with headless Microsoft Edge.

Masked automatically in the terminal images: AWS account ID, IAM user name, ALB hostname, OpenSearch endpoint, RDS endpoint, Elastic IP addresses. The browser images show no hostnames or account IDs.

Two terminal images are not fresh command runs:

- `11-debug-migration.png` is rebuilt from the output recorded when the failure happened. The failed pods no longer exist.
- `12-up-finished.png` is the tail of `up.log` from the last real `scripts/up.sh` run, with the Fluent Bit chart notes removed for length.

## Files

| File | Shows | Priority |
|------|-------|-----------------|
| `00-architecture.png` | Full AWS architecture with icons and the seven flows | Cover image |
| `01-cluster.png` | `kubectl get nodes` and `kubectl get pods -A` | Core |
| `02-workloads.png` | Helm releases, Deployment, HPA, PDB, Ingress | Optional |
| `03-terraform.png` | 48 resources in state, `No changes` on plan | Optional |
| `04-api.png` | Create, update, list incidents; `422` on bad input | Optional |
| `05-opshost-security.png` | Ops host: no public IP, no SSH key, no inbound rules, SSM online | Optional |
| `06-automation.png` | `cost_guard.py` runway and `orphan_scan.py` billing list | Optional |
| `07-opshost-ssm.png` | Ansible banner, Docker, Helm, `kubectl get nodes` run on the ops host through SSM | Optional |
| `08-hpa.png` | HPA going from 2 to 4 replicas, CPU 649% of request | Core |
| `09-pod-kill.png` | `200 502 200 ...` after deleting a pod under traffic | Core |
| `10-ansible.png` | Playbook rerun ending `ok=11 changed=0 failed=0` (idempotent) | Core |
| `11-debug-migration.png` | The `ModuleNotFoundError` and the one-line fix | Core |
| `12-up-finished.png` | `scripts/up.sh` ending with `Platform is up.` | Core |
| `13-database-schema.png` | `\dt`, `\d incidents`, Alembic revision `0001` | Optional |
| `14-database-data.png` | Incident rows, counts by severity and status, connection pools per pod | Core |
| `15-database-rds.png` | TLS 1.3 connection details and RDS settings (not public, encrypted) | Optional |
| `20-api-docs.png` | Swagger UI served by the API | Optional |
| `21-dashboards-app-logs.png` | OpenSearch Dashboards Discover: 214,846 app log records with parsed fields | Core |
| `22-dashboards-errors.png` | Query `app.msg:request and app.status >= 400` | Optional |

The eight that tell the story best: `00`, `12`, `01`, `21`, `08`, `09`, `11`, `10`.

## Not captured

- AWS Console pages (EKS cluster, VPC resource map). They need your console sign-in. Take them by hand if you want them, and crop out the account ID in the top-right menu.

## Regenerate

The platform must be up. From Git Bash, in the project root:

```bash
python -m venv .shots && .shots/Scripts/python -m pip install playwright
```

```bash
bash tools/screenshots/capture.sh
```

```bash
.shots/Scripts/python tools/screenshots/render.py terminal
```

```bash
.shots/Scripts/python tools/screenshots/render.py diagram
```

For the browser images, start `bash scripts/dashboards.sh` in another terminal first, then:

```bash
.shots/Scripts/python tools/screenshots/render.py browser
```

To change the diagram, edit `tools/screenshots/diagram.html` and rerun the `diagram` step.
