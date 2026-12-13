#!/usr/bin/env bash
# Run the demo commands against the live platform and save their real output as text.
# render.py turns each capture into a terminal-style PNG.
# Usage: tools/screenshots/capture.sh   (from Git Bash, platform must be up)
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/lib.sh"
cd "$ROOT"
OUT="$ROOT/tools/screenshots/captures"
mkdir -p "$OUT"

# run <file> <command...>: record the command line as typed, then its output.
run() {
  local file="$OUT/$1"; shift
  printf '$ %s\n' "$*" >> "$file"
  eval "$*" >> "$file" 2>&1
  printf '\n' >> "$file"
}
rm -f "$OUT"/*.txt

ALB="http://$(kubectl -n app get ingress incident-desk-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')"
OPS="$(tf_out platform ops_instance_id)"
export ALB OPS

run 01-cluster.txt "kubectl get nodes"
run 01-cluster.txt "kubectl get pods -A"

run 02-workloads.txt "helm list -A | cut -c1-120"
run 02-workloads.txt "kubectl -n app get deploy,hpa,pdb,ingress"

run 03-terraform.txt "terraform -chdir=terraform/platform state list | wc -l"
run 03-terraform.txt "terraform -chdir=terraform/platform plan -lock=false -no-color | tail -6"

run 04-api.txt "curl -s -X POST \$ALB/api/incidents -H 'content-type: application/json' -d '{\"title\":\"Checkout latency high\",\"severity\":\"sev2\",\"description\":\"p99 above 2s\"}' | jq ."
run 04-api.txt "curl -s -X POST \$ALB/api/incidents -H 'content-type: application/json' -d '{\"title\":\"Payment webhook failures\",\"severity\":\"sev1\"}' | jq -c ."
run 04-api.txt "curl -s -X PATCH \$ALB/api/incidents/2 -H 'content-type: application/json' -d '{\"status\":\"mitigated\"}' | jq -c '{id,title,status}'"
run 04-api.txt "curl -s \$ALB/api/incidents | jq -c '.[] | {id,severity,status,title}'"
run 04-api.txt "curl -s -o /dev/null -w '%{http_code}\n' -X POST \$ALB/api/incidents -H 'content-type: application/json' -d '{\"title\":\"x\",\"severity\":\"sev9\"}'"

run 05-opshost-security.txt "aws ec2 describe-instances --instance-ids \$OPS --query 'Reservations[0].Instances[0].{PublicIp:PublicIpAddress,SshKey:KeyName,Subnet:SubnetId,Type:InstanceType}' --output table"
run 05-opshost-security.txt "aws ec2 describe-security-groups --filters Name=group-name,Values=incident-desk-ops-host --query 'SecurityGroups[0].IpPermissions'"
run 05-opshost-security.txt "aws ssm describe-instance-information --filters Key=InstanceIds,Values=\$OPS --query 'InstanceInformationList[0].[PingStatus,PlatformName,PlatformVersion]' --output text"

run 06-automation.txt "python automation/cost_guard.py"
run 06-automation.txt "python automation/orphan_scan.py"

# Ops host: commands run remotely through SSM.
CID="$(aws ssm send-command --instance-ids "$OPS" --document-name AWS-RunShellScript \
  --parameters 'commands=["cat /etc/motd","docker --version","helm version --short","sudo -u ec2-user kubectl get nodes"]' \
  --query Command.CommandId --output text | tr -d '\r')"
sleep 8
export CID
run 07-opshost-ssm.txt "aws ssm get-command-invocation --command-id \$CID --instance-id \$OPS --query StandardOutputContent --output text"

# Autoscaling under load.
F="$OUT/08-hpa.txt"
printf '$ kubectl -n app run load --image=busybox --restart=Never -- sh -c "<8 parallel request loops>"\n' >> "$F"
kubectl -n app run load --image=busybox --restart=Never -- sh -c \
  'for i in 1 2 3 4 5 6 7 8; do (while true; do wget -q -O- http://incident-desk-api/api/incidents >/dev/null; done) & done; sleep 170' >> "$F" 2>&1
printf '\n$ kubectl -n app get hpa incident-desk-api -w\n' >> "$F"
kubectl -n app get hpa incident-desk-api >> "$F" 2>&1
for _ in 1 2 3 4 5 6 7 8; do
  sleep 20
  kubectl -n app get hpa incident-desk-api --no-headers >> "$F" 2>&1
done
kubectl -n app delete pod load --now >/dev/null 2>&1
printf '\n' >> "$F"
run 08-hpa.txt "kubectl -n app get pods"

# Pod failure under traffic.
run 09-pod-kill.txt "kubectl -n app delete pod \$(kubectl -n app get pods -l app.kubernetes.io/name=incident-desk -o jsonpath='{.items[0].metadata.name}') --wait=false"
run 09-pod-kill.txt "for i in \$(seq 1 12); do curl -s -o /dev/null -m 5 -w '%{http_code} ' \$ALB/api/incidents; sleep 1; done; echo"
run 09-pod-kill.txt "kubectl -n app get pods"

# Ansible rerun: shows idempotency.
F="$OUT/10-ansible.txt"
printf '$ scripts/ansible.sh\n' >> "$F"
bash scripts/ansible.sh 2>&1 | grep -vE "DEPRECATION|Deprecation|reserved name" | sed -n '/PLAY \[/,$p' >> "$F"


# Database: queries from a psql client pod inside the cluster, and the RDS settings.
kubectl apply -f k8s/psql-client.yaml >/dev/null
kubectl -n app wait --for=condition=Ready pod/psql --timeout=120s >/dev/null
run 13-database-schema.txt "kubectl -n app exec psql -- psql -c '\dt'"
run 13-database-schema.txt "kubectl -n app exec psql -- psql -c '\d incidents'"
run 13-database-schema.txt "kubectl -n app exec psql -- psql -c 'select * from alembic_version;'"
run 14-database-data.txt "kubectl -n app exec psql -- psql -c 'select id, severity, status, title, created_at from incidents order by id;'"
run 14-database-data.txt "kubectl -n app exec psql -- psql -c 'select severity, status, count(*) from incidents group by 1,2 order by 1,2;'"
run 14-database-data.txt "kubectl -n app exec psql -- psql -c \"select usename, client_addr, state, count(*) from pg_stat_activity where datname='incidents' group by 1,2,3 order by 4 desc;\""
run 15-database-rds.txt "kubectl -n app exec psql -- psql -c '\conninfo' | grep -E 'Parameter|---|Database|Client User|Host|Port|SSL Connection|SSL Protocol|SSL Cipher|Superuser'"
run 15-database-rds.txt "aws rds describe-db-instances --db-instance-identifier incident-desk-db --query 'DBInstances[0].{Engine:Engine,Version:EngineVersion,Class:DBInstanceClass,Status:DBInstanceStatus,Public:PubliclyAccessible,Encrypted:StorageEncrypted,MultiAZ:MultiAZ,StorageGB:AllocatedStorage,StorageType:StorageType}' --output table"
kubectl delete -f k8s/psql-client.yaml --now >/dev/null

echo "captures written to $OUT"
