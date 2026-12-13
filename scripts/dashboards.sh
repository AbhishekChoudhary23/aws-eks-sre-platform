#!/usr/bin/env bash
# Open OpenSearch Dashboards on https://localhost:8443/_dashboards.
# The domain lives in private subnets, so this starts a small TCP proxy pod in the
# cluster and port-forwards to it. Press Ctrl+C to stop; the pod is removed on exit.
#
# Run this from Git Bash. From PowerShell use scripts\dashboards.ps1 instead.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_tools terraform kubectl
OS_ENDPOINT="$(tf_out platform opensearch_endpoint)"
POD="os-proxy"

if netstat -an 2>/dev/null | grep -E "[:.]8443 .*LISTEN" >/dev/null; then
  die "Port 8443 is already in use. Close the other dashboards session first"
fi

cleanup() { kubectl -n "$LOG_NS" delete pod "$POD" --now --ignore-not-found >/dev/null 2>&1 || true; }
trap cleanup EXIT

start_proxy() {
  cleanup
  kubectl -n "$LOG_NS" run "$POD" --image=alpine/socat --restart=Never --     tcp-listen:8443,fork,reuseaddr "tcp-connect:$OS_ENDPOINT:443" >/dev/null
  kubectl -n "$LOG_NS" wait --for=condition=Ready "pod/$POD" --timeout=120s >/dev/null
}

start_proxy
cat <<EOF
Open:      https://localhost:8443/_dashboards   (accept the certificate warning)
User:      admin
Password:  terraform -chdir=terraform/platform output -raw opensearch_password
Stop with Ctrl+C.
EOF

# kubectl port-forward exits with "lost connection to pod" now and then. Reconnect until Ctrl+C.
while true; do
  kubectl -n "$LOG_NS" port-forward "pod/$POD" 8443:8443 || true
  echo "Tunnel dropped; reconnecting..."
  sleep 2
  kubectl -n "$LOG_NS" get pod "$POD" -o jsonpath='{.status.phase}' 2>/dev/null | grep -q Running || start_proxy
done
