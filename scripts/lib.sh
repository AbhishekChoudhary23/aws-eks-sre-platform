#!/usr/bin/env bash
# Shared settings and helpers for up.sh and down.sh.

# Stop Git Bash on Windows from rewriting arguments that look like Unix paths.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"
export AWS_PAGER=""

# On Git Bash use the Windows form (D:/...) so terraform.exe, docker and python accept the path.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"
REGION="${AWS_REGION:-ap-south-1}"
# Account-specific values live in scripts/config.env, which is not committed.
CONFIG="$ROOT/scripts/config.env"
[ -f "$CONFIG" ] || { printf 'ERROR: %s missing. Copy scripts/config.env.example and fill it in.\n' "$CONFIG" >&2; exit 1; }
# shellcheck source=/dev/null
source "$CONFIG"
: "${STATE_BUCKET:?set STATE_BUCKET in scripts/config.env}" "${EXPECTED_ACCOUNT:?set EXPECTED_ACCOUNT in scripts/config.env}"
# Every terraform init picks up the state bucket from here.
export TF_CLI_ARGS_init="-backend-config=bucket=$STATE_BUCKET"
RELEASE="incident-desk"
APP_NS="app"
LOG_NS="logging"

export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"

step() { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Terraform output without the carriage return the Windows binary appends.
tf_out() { terraform -chdir="$ROOT/terraform/$1" output -raw "$2" | tr -d '\r'; }

require_tools() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed or not on PATH"
  done
}

check_account() {
  local account
  account="$(aws sts get-caller-identity --query Account --output text | tr -d '\r')" \
    || die "AWS credentials are not working"
  [ "$account" = "$EXPECTED_ACCOUNT" ] \
    || die "Logged in to account $account, expected $EXPECTED_ACCOUNT"
}

confirm() {
  [ "${ASSUME_YES:-0}" = "1" ] && return 0
  local answer
  read -r -p "$1 Type 'yes' to continue: " answer
  [ "$answer" = "yes" ] || die "Cancelled"
}
