#!/usr/bin/env bash
# Run the ops-host playbook from the Ansible container. Called by up.sh; safe to rerun.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_tools aws terraform docker
CLUSTER="$(tf_out platform cluster_name)"
OPS_ID="$(tf_out platform ops_instance_id)"

step "Wait for the ops host to register with SSM"
for _ in $(seq 1 30); do
  PING="$(aws ssm describe-instance-information \
    --filters "Key=InstanceIds,Values=$OPS_ID" \
    --query 'InstanceInformationList[0].PingStatus' --output text | tr -d '\r')"
  [ "$PING" = "Online" ] && break
  sleep 10
done
[ "$PING" = "Online" ] || die "Ops host $OPS_ID is not online in SSM"

step "Build the Ansible image"
docker build -q -t incident-desk-ansible "$ROOT/ansible"

# Docker on Windows needs a Windows-style host path for the credentials mount.
HOST_AWS="$(cd "${USERPROFILE:-$HOME}/.aws" && { pwd -W 2>/dev/null || pwd; })"

step "Run the playbook"
docker run --rm \
  -v "$ROOT/ansible:/ansible" \
  -v "$HOST_AWS:/root/.aws:ro" \
  -e AWS_PROFILE -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN \
  -e AWS_REGION="$REGION" -e AWS_DEFAULT_REGION="$REGION" \
  -e ANSIBLE_CONFIG=/ansible/ansible.cfg \
  incident-desk-ansible playbook.yml \
  -e "region=$REGION" -e "cluster_name=$CLUSTER" -e "ssm_bucket=$STATE_BUCKET"
