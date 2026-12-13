"""Check that relative links resolve and that quoted code still exists in the source files."""
import io
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
docs = [os.path.join(ROOT, "docs", "INTERVIEW.md")]
learn = os.path.join(ROOT, "docs", "learning")
docs += [os.path.join(learn, f) for f in sorted(os.listdir(learn)) if f.endswith(".md")]

bad = 0
link = re.compile(r"\]\(([^)]+)\)")
for path in docs:
    text = io.open(path, encoding="utf-8").read()
    in_code = False
    count = images = 0
    for line in text.split("\n"):
        if line.startswith("```"):
            in_code = not in_code
            continue
        if in_code:
            continue
        for target in link.findall(line):
            if target.startswith(("http://", "https://", "#")):
                continue
            count += 1
            if target.endswith(".png"):
                images += 1
            resolved = os.path.normpath(os.path.join(os.path.dirname(path), target.split("#")[0]))
            if not os.path.exists(resolved):
                bad += 1
                print("BROKEN", os.path.relpath(path, ROOT), "->", target)
    words = len(text.split())
    print(f"{os.path.relpath(path, ROOT):42} {words:6} words  {count:3} local links  {images:2} images")

# Snippets quoted in the guide that must still appear in the real files.
quotes = {
    "scripts/lib.sh": ["export MSYS_NO_PATHCONV=1", "pwd -W 2>/dev/null || pwd", "tr -d '\\r'", "check_account()", "require_tools()"],
    "scripts/up.sh": ["L-1216C47A", "cost_guard.py", "--set-string image.tag", "for attempt in 1 2 3", "Already deployed; skipping", "--platform linux/amd64", "seq 1 40"],
    "scripts/down.sh": ["kubectl delete ingress --all", "orphan_scan.py", "destroy -input=false -auto-approve"],
    "app/Dockerfile": ["USER 10001", "COPY --from=build /install /usr/local", "PYTHONUNBUFFERED=1"],
    "app/alembic.ini": ["prepend_sys_path = ."],
    "app/app/main.py": ['status = 500', '"incident_status"', 'Literal["sev1", "sev2", "sev3", "sev4"]', '("/healthz", "/readyz")'],
    "app/app/db.py": ["def database_url()", 'os.getenv("DATABASE_URL")'],
    "app/app/os_bootstrap.py": ["rolesmapping/log_writer", "ism_template", "indices_all"],
    "terraform/platform/eks.tf": ["bootstrap_cluster_creator_admin_permissions", 'toset(["vpc-cni", "kube-proxy"])', 'toset(["coredns", "metrics-server"])', "AmazonEKSClusterAdminPolicy"],
    "terraform/platform/irsa.tf": ["system:serviceaccount:logging:fluent-bit", "es:ESHttp*", "sts:AssumeRoleWithWebIdentity"],
    "terraform/platform/rds.tf": ["publicly_accessible    = false", "skip_final_snapshot", "storage_encrypted = true"],
    "terraform/platform/opensearch.tf": ["Policy-Min-TLS-1-2-2019-07", "internal_user_database_enabled = true"],
    "terraform/platform/opshost.tf": ['http_tokens   = "required"', "al2023-ami-kernel-default-x86_64"],
    "terraform/platform/versions.tf": ["use_lockfile = true", "default_tags"],
    "terraform/bootstrap/main.tf": ['image_tag_mutability = "IMMUTABLE"', "scan_on_push = true"],
    "helm/incident-desk/templates/jobs.yaml": ["helm.sh/hook: pre-install,pre-upgrade", "before-hook-creation,hook-succeeded", "activeDeadlineSeconds: 300", "backoffLimit: 3"],
    "helm/incident-desk/templates/deployment.yaml": ["if not .Values.autoscaling.enabled", "topologySpreadConstraints"],
    "helm/incident-desk/templates/_helpers.tpl": ["readOnlyRootFilesystem: true", 'required "image.repository is required"'],
    "helm/values/fluent-bit.yaml": ["Merge_Log_Key       app", "Exclude_Path", "Trace_Error         On", "Replace_Dots        On"],
    "ansible/playbook.yml": ["amazon.aws.aws_ssm", "changed_when: false", "notify: Restart sshd", "postgresql17", "creates:"],
    "ansible/inventory/aws_ec2.yml": ["tag:Role: ops-host", "instance-id"],
    "automation/cost_guard.py": ["get_account_plan_state", "return 1"],
    "automation/orphan_scan.py": ["describe_nat_gateways", "def check("],
    "k8s/psql-client.yaml": ["secretKeyRef", "PGSSLMODE"],
}
for rel, needles in quotes.items():
    full = os.path.join(ROOT, rel)
    if not os.path.exists(full):
        bad += 1
        print("MISSING FILE", rel)
        continue
    body = io.open(full, encoding="utf-8").read()
    for needle in needles:
        if needle not in body:
            bad += 1
            print("NOT FOUND in", rel, ":", needle)

print("problems:", bad)
sys.exit(1 if bad else 0)
