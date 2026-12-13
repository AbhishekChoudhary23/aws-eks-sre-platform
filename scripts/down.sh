#!/usr/bin/env bash
# Destroy everything this project created, then scan the region for leftovers.
#
# Usage: scripts/down.sh [-y] [--all]
#   --all   also delete the ECR repository and its images (the bootstrap stack)
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DESTROY_BOOTSTRAP=0
for arg in "$@"; do
  case "$arg" in
    -y|--yes) ASSUME_YES=1 ;;
    --all)    DESTROY_BOOTSTRAP=1 ;;
    *) die "Unknown argument: $arg" ;;
  esac
done

require_tools aws terraform helm kubectl
check_account
confirm "This destroys the Incident Desk platform in account $EXPECTED_ACCOUNT ($REGION)."

terraform -chdir="$ROOT/terraform/platform" init -input=false >/dev/null
CLUSTER="$(tf_out platform cluster_name 2>/dev/null || true)"
VPC_ID="$(tf_out platform vpc_id 2>/dev/null || true)"

# The load balancer is created by the in-cluster controller, not by Terraform.
# It must be removed first or the VPC cannot be deleted.
if [ -n "$CLUSTER" ] && aws eks describe-cluster --name "$CLUSTER" >/dev/null 2>&1; then
  step "Remove Helm releases and ingresses"
  aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" >/dev/null
  helm uninstall fluent-bit -n "$LOG_NS" --ignore-not-found || true
  helm uninstall "$RELEASE" -n "$APP_NS" --ignore-not-found --wait --timeout 5m || true
  kubectl delete ingress --all --all-namespaces --timeout=180s || true

  step "Wait for load balancers in $VPC_ID to disappear"
  for _ in $(seq 1 30); do
    LEFT="$(aws elbv2 describe-load-balancers \
      --query "length(LoadBalancers[?VpcId=='$VPC_ID'])" --output text | tr -d '\r')"
    [ "$LEFT" = "0" ] && break
    echo "  $LEFT load balancer(s) remaining"
    sleep 10
  done
  [ "$LEFT" = "0" ] || warn "Load balancers still exist in $VPC_ID. Terraform destroy may stall on the VPC"

  helm uninstall aws-load-balancer-controller -n kube-system --ignore-not-found || true
else
  echo "No running cluster found; skipping the Kubernetes cleanup"
fi

step "Terraform destroy: platform"
terraform -chdir="$ROOT/terraform/platform" destroy -input=false -auto-approve

if [ "$DESTROY_BOOTSTRAP" = "1" ]; then
  step "Terraform destroy: bootstrap (ECR)"
  terraform -chdir="$ROOT/terraform/bootstrap" init -input=false >/dev/null
  terraform -chdir="$ROOT/terraform/bootstrap" destroy -input=false -auto-approve
fi

step "Scan $REGION for anything still billing"
# The scan covers the whole region, so it also reports resources from other projects.
python "$ROOT/automation/orphan_scan.py" --region "$REGION" \
  || warn "Billable resources remain. Review the list above"
