#!/usr/bin/env bash
# Create everything: ECR, image, VPC, EKS, RDS, OpenSearch, ops host, Helm releases.
# Takes about 30 minutes and costs about $0.49 per hour until scripts/down.sh is run.
#
# Usage: scripts/up.sh [-y] [--skip-ansible]
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SKIP_ANSIBLE=0
for arg in "$@"; do
  case "$arg" in
    -y|--yes)       ASSUME_YES=1 ;;
    --skip-ansible) SKIP_ANSIBLE=1 ;;
    *) die "Unknown argument: $arg" ;;
  esac
done

step "Preflight"
require_tools aws terraform docker helm kubectl curl
check_account
docker info >/dev/null 2>&1 || die "Docker is not running"

# Two nodes (4 vCPU) plus the ops host (2 vCPU).
VCPU_QUOTA="$(aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A \
  --query Quota.Value --output text | tr -d '\r')"
[ "${VCPU_QUOTA%.*}" -ge 6 ] || die "EC2 vCPU quota is $VCPU_QUOTA, need at least 6"
echo "Account $EXPECTED_ACCOUNT, region $REGION, vCPU quota $VCPU_QUOTA"
python "$ROOT/automation/cost_guard.py" || die "Not enough credits to start a session"

confirm "This creates billable AWS resources (about \$0.49 per hour)."

step "Terraform bootstrap (ECR)"
terraform -chdir="$ROOT/terraform/bootstrap" init -input=false
terraform -chdir="$ROOT/terraform/bootstrap" apply -input=false -auto-approve
ECR_URL="$(tf_out bootstrap ecr_api_url)"

step "Build and push the API image"
# The repository is immutable, so every build gets a new tag.
IMAGE_TAG="$(date +%Y%m%d%H%M%S)"
aws ecr get-login-password | docker login --username AWS --password-stdin "${ECR_URL%%/*}"
docker build --platform linux/amd64 -t "$ECR_URL:$IMAGE_TAG" "$ROOT/app"
docker push "$ECR_URL:$IMAGE_TAG"

step "Terraform platform (VPC, EKS, RDS, OpenSearch, ops host). About 25 minutes"
terraform -chdir="$ROOT/terraform/platform" init -input=false
terraform -chdir="$ROOT/terraform/platform" apply -input=false -auto-approve

CLUSTER="$(tf_out platform cluster_name)"
VPC_ID="$(tf_out platform vpc_id)"
OS_ENDPOINT="$(tf_out platform opensearch_endpoint)"
FLUENTBIT_ROLE="$(tf_out platform fluentbit_role_arn)"
OPS_ID="$(tf_out platform ops_instance_id)"

step "Connect kubectl to $CLUSTER"
aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION"
kubectl wait --for=condition=Ready nodes --all --timeout=300s

step "Helm: AWS Load Balancer Controller"
helm repo add eks https://aws.github.io/eks-charts --force-update >/dev/null
helm repo add fluent https://fluent.github.io/helm-charts --force-update >/dev/null
# Chart repositories on GitHub Pages fail now and then; retry before giving up.
for attempt in 1 2 3; do
  helm repo update >/dev/null 2>&1 && break
  [ "$attempt" = "3" ] && die "Could not update Helm repositories"
  sleep 10
done
# Install once only: every upgrade of this chart issues a new webhook certificate, and the
# API server rejects the webhook until the controller pods restart with it.
if helm status aws-load-balancer-controller -n kube-system 2>/dev/null | grep -q "STATUS: deployed"; then
  echo "Already deployed; skipping"
else
  helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
    --namespace kube-system \
    --set clusterName="$CLUSTER" \
    --set region="$REGION" \
    --set vpcId="$VPC_ID" \
    --set serviceAccount.create=true \
    --set serviceAccount.name=aws-load-balancer-controller \
    --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$(tf_out platform alb_controller_role_arn)" \
    --wait --timeout 5m
fi
kubectl -n kube-system rollout status deployment/aws-load-balancer-controller --timeout=180s

step "Kubernetes secrets"
kubectl create namespace "$APP_NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace "$LOG_NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$APP_NS" create secret generic incident-desk-db \
  --from-literal=DB_HOST="$(tf_out platform db_host)" \
  --from-literal=DB_NAME="$(tf_out platform db_name)" \
  --from-literal=DB_USER="$(tf_out platform db_username)" \
  --from-literal=DB_PASSWORD="$(tf_out platform db_password)" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$APP_NS" create secret generic incident-desk-opensearch \
  --from-literal=OS_USER="$(tf_out platform opensearch_username)" \
  --from-literal=OS_PASSWORD="$(tf_out platform opensearch_password)" \
  --dry-run=client -o yaml | kubectl apply -f -

step "Helm: Incident Desk (runs the migration and the OpenSearch bootstrap)"
helm upgrade --install "$RELEASE" "$ROOT/helm/incident-desk" \
  --namespace "$APP_NS" \
  --set image.repository="$ECR_URL" \
  --set-string image.tag="$IMAGE_TAG" \
  --set opensearch.enabled=true \
  --set opensearch.endpoint="$OS_ENDPOINT" \
  --set opensearch.fluentbitRoleArn="$FLUENTBIT_ROLE" \
  --wait --timeout 15m

step "Helm: Fluent Bit"
helm upgrade --install fluent-bit fluent/fluent-bit \
  --namespace "$LOG_NS" \
  -f "$ROOT/helm/values/fluent-bit.yaml" \
  --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$FLUENTBIT_ROLE" \
  --set "env[0].name=OS_HOST" --set "env[0].value=$OS_ENDPOINT" \
  --set "env[1].name=AWS_REGION" --set "env[1].value=$REGION" \
  --wait --timeout 5m

if [ "$SKIP_ANSIBLE" = "0" ]; then
  step "Ansible: configure the ops host over SSM"
  # A failure here does not undo the platform; rerun with scripts/ansible.sh.
  "$ROOT/scripts/ansible.sh" || warn "Ansible failed. The rest of the platform is up. Rerun scripts/ansible.sh"
fi

step "Smoke test"
ALB=""
for _ in $(seq 1 40); do
  ALB="$(kubectl -n "$APP_NS" get ingress "$RELEASE-api" \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  if [ -n "$ALB" ] && curl -fsS -m 5 "http://$ALB/healthz" >/dev/null 2>&1; then
    break
  fi
  sleep 15
done
[ -n "$ALB" ] || die "The ingress never received a load balancer address"
curl -fsS -m 10 "http://$ALB/healthz" || die "The API did not answer on http://$ALB/healthz"

cat <<EOF


Platform is up.

  API:         http://$ALB/api/incidents
  API docs:    http://$ALB/docs
  Dashboards:  scripts/dashboards.sh  (Git Bash)  or  scripts\dashboards.ps1  (PowerShell),
               then open https://localhost:8443/_dashboards as user 'admin'. Password:
               terraform -chdir=terraform/platform output -raw opensearch_password

  Ops host shell:  aws ssm start-session --target $OPS_ID --region $REGION

This is costing about \$0.49 per hour. Run scripts/down.sh when you finish.
EOF
