# Chapter 12: Automation and scripting

## Why it exists

Each tool so far automates one layer. Something still has to run them in the right order, pass values between them, check that conditions are safe, and stop cleanly when a step fails. That glue is ordinary scripting, and writing it well is a core SRE skill.

This project uses **Bash** for orchestration (running other programs in order) and **Python** where logic or an API call is involved.

## Core ideas

### When Bash, when Python

| Use Bash when | Use Python when |
|---------------|-----------------|
| Mostly calling other command-line tools | Calling an API and working with the response |
| Little logic | Loops, data structures, error handling |
| Short | Anything you want to unit test |

### Safe Bash

Bash by default keeps going after an error. Three settings change that:

```bash
set -euo pipefail
```

| Setting | Effect |
|---------|--------|
| `-e` | Exit as soon as any command fails |
| `-u` | Treat an unset variable as an error (catches typos) |
| `-o pipefail` | A pipeline fails if any command in it fails, not only the last |

Other habits used throughout this project:

- **Quote variables**: `"$ROOT/app"`. The project folder name contains spaces; unquoted, it would split into three words.
- **Check tools before starting**, so a missing program fails in the first second, not the twentieth minute.
- **Fail with a message**: `die "reason"`.
- **Print the current step**, so a log shows where it stopped.

### Exit codes

Every program returns a number when it ends. `0` means success; anything else means failure. `set -e` acts on this, `&&` and `||` chain on it, and CI systems decide pass or fail from it. A script that prints "Error" but exits `0` is lying to whatever called it.

### Idempotent scripts

Infrastructure scripts fail part-way for ordinary reasons: a timeout, a network blip. You need to fix the cause and run again. So every step must be safe to repeat:

| Not repeatable | Repeatable |
|----------------|------------|
| `kubectl create namespace app` | `kubectl create namespace app --dry-run=client -o yaml \| kubectl apply -f -` |
| `helm install` | `helm upgrade --install` |
| `aws ... create-...` | `terraform apply` |

### Preflight checks and guardrails

A **preflight check** verifies conditions before doing anything expensive. A **guardrail** refuses to act when acting would be dangerous. Both are cheap and prevent expensive mistakes.

### Retries

Anything that crosses the public internet fails occasionally. A long script should retry such steps a few times before giving up.

### boto3

**boto3** is the AWS library for Python. The pattern is always the same:

```python
client = boto3.client("ec2", region_name="ap-south-1")
response = client.describe_instances()
```

Credentials come from the same place the AWS CLI uses. Responses are Python dictionaries.

## In this project

### The shared library

[scripts/lib.sh](../../scripts/lib.sh) is loaded by every script with `source`. It holds the settings and helpers so they exist once.

```bash
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"
export AWS_PAGER=""

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"
```

- `MSYS_NO_PATHCONV=1` stops Git Bash on Windows from rewriting arguments that start with `/`.
- `AWS_PAGER=""` stops the AWS CLI from opening a pager and hanging the script.
- `ROOT` finds the project folder from the script's own location, so the scripts work from any directory. `pwd -W` gives a Windows-style path (`D:/...`) that `terraform.exe`, Docker and `python.exe` accept; on Linux and macOS it falls back to `pwd`.

Helpers:

```bash
step() { printf '\n==> %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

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
```

- `>&2` sends errors to standard error, the correct stream for them.
- `tr -d '\r'` removes the carriage return Windows programs append to output. Without it a value such as a cluster name carries an invisible extra character and later commands fail in confusing ways.
- `check_account` is a guardrail: it refuses to run in any AWS account except the intended one.

### up.sh, phase by phase

[scripts/up.sh](../../scripts/up.sh).

**Preflight:**

```bash
require_tools aws terraform docker helm kubectl curl
check_account
docker info >/dev/null 2>&1 || die "Docker is not running"

VCPU_QUOTA="$(aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A \
  --query Quota.Value --output text | tr -d '\r')"
[ "${VCPU_QUOTA%.*}" -ge 6 ] || die "EC2 vCPU quota is $VCPU_QUOTA, need at least 6"

python "$ROOT/automation/cost_guard.py" || die "Not enough credits to start a session"

confirm "This creates billable AWS resources (about \$0.49 per hour)."
```

Five checks before a single resource is created: tools, account, Docker, quota, credits. Then a human confirmation, skippable with `-y` for automation.

`${VCPU_QUOTA%.*}` removes everything from the last dot onward, turning `8.0` into `8` so it can be compared as a whole number.

**The retry:**

```bash
for attempt in 1 2 3; do
  helm repo update >/dev/null 2>&1 && break
  [ "$attempt" = "3" ] && die "Could not update Helm repositories"
  sleep 10
done
```

Added after this exact step failed once on a network blip and wasted a run.

**Install once:**

```bash
if helm status aws-load-balancer-controller -n kube-system 2>/dev/null | grep -q "STATUS: deployed"; then
  echo "Already deployed; skipping"
else
  helm upgrade --install aws-load-balancer-controller ...
fi
kubectl -n kube-system rollout status deployment/aws-load-balancer-controller --timeout=180s
```

Added after rerunning the upgrade broke the cluster (Chapter 7).

**A non-fatal step:**

```bash
"$ROOT/scripts/ansible.sh" || warn "Ansible failed. The rest of the platform is up. Rerun scripts/ansible.sh"
```

The ops host is not required for the application to serve traffic. A failure there should not abort a deploy that otherwise worked. Deciding which failures are fatal is a design choice.

**The smoke test:**

```bash
for _ in $(seq 1 40); do
  ALB="$(kubectl -n "$APP_NS" get ingress "$RELEASE-api" \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  if [ -n "$ALB" ] && curl -fsS -m 5 "http://$ALB/healthz" >/dev/null 2>&1; then
    break
  fi
  sleep 15
done
curl -fsS -m 10 "http://$ALB/healthz" || die "The API did not answer on http://$ALB/healthz"
```

A load balancer takes a few minutes to become reachable. The loop polls for up to ten minutes. The script reports success only after a real request succeeds end to end. "The commands ran" and "the system works" are different claims; this checks the second.

### down.sh: order matters

[scripts/down.sh](../../scripts/down.sh):

```bash
helm uninstall "$RELEASE" -n "$APP_NS" --ignore-not-found --wait --timeout 5m || true
kubectl delete ingress --all --all-namespaces --timeout=180s || true

for _ in $(seq 1 30); do
  LEFT="$(aws elbv2 describe-load-balancers \
    --query "length(LoadBalancers[?VpcId=='$VPC_ID'])" --output text | tr -d '\r')"
  [ "$LEFT" = "0" ] && break
  sleep 10
done

terraform -chdir="$ROOT/terraform/platform" destroy -input=false -auto-approve
python "$ROOT/automation/orphan_scan.py" --region "$REGION" || warn "Billable resources remain"
```

The load balancer was created by a controller in the cluster, so Terraform does not know about it. It must be deleted while the controller is still alive to delete it, and before Terraform removes the VPC it lives in. Teardown runs in the reverse order of creation.

`|| true` on the cleanup lines means "continue even if this fails". In a teardown you want to get as far as possible.

The script ends by scanning for leftovers, so its last output answers "is anything still costing money?".

### cost_guard.py

[automation/cost_guard.py](../../automation/cost_guard.py):

```python
state = boto3.client("freetier", region_name="us-east-1").get_account_plan_state()
credits = state.get("accountPlanRemainingCredits", {}).get("amount")

usable = max(credits - args.reserve, 0)
hours = usable / args.hourly_rate
print(f"runway at ${args.hourly_rate}/h: {hours:.0f} hours, about {hours / 4:.0f} four-hour sessions")

if usable <= 0:
    print("STOP: credits are at or below the reserve")
    return 1
```

It reads remaining credits, subtracts a reserve, and converts to hours of runway. It **returns 1** when the reserve is reached. That exit code is what lets `up.sh` use it as a gate.

On this Free-plan account, running out of credits closes the account. The guard turns a silent risk into a hard stop.

### orphan_scan.py

[automation/orphan_scan.py](../../automation/orphan_scan.py) asks each billable service what exists in the region:

```python
def check(label: str, fetch) -> None:
    try:
        billable.extend(f"{label}: {item}" for item in fetch())
    except ClientError as error:
        print(f"warning: could not check {label}: {error.response['Error']['Code']}", file=sys.stderr)

check("NAT gateway", lambda: [
    n["NatGatewayId"] for n in ec2.describe_nat_gateways(Filters=[{
        "Name": "state", "Values": ["pending", "available"],
    }])["NatGateways"]
])
```

One helper wraps every check, so a permission error on one service prints a warning and the scan carries on. It exits `1` when anything billable is found.

It is **read-only**. A script that only looks can be run at any time without risk, which is a useful property for a safety tool.

It scans the whole region, not just this project. That is how it found an unrelated OpenSearch domain that was consuming credits before this project had created anything.

### os_bootstrap.py

Covered in Chapter 10. Note here that it waits for its dependency, makes idempotent `PUT` calls, and raises an error with the response body on any unexpected status.

### The screenshot tooling

[tools/screenshots/capture.sh](../../tools/screenshots/capture.sh) and [render.py](../../tools/screenshots/render.py) are also automation: they run the demo commands, save the output, mask account IDs and hostnames, and render images. Documentation that can be regenerated stays accurate.

## See it yourself

![Automations](../screenshots/06-automation.png)

```bash
python automation/cost_guard.py; echo "exit code: $?"
```

```bash
python automation/orphan_scan.py; echo "exit code: $?"
```

With the platform up, the scan exits `1` and lists every billable resource. After `scripts/down.sh` it should exit `0`.

Check script syntax without running anything:

```bash
bash -n scripts/up.sh
```

Read the phases of the last run:

```bash
grep -nE "^==>|Error" up.log
```

![up.sh finishing](../screenshots/12-up-finished.png)

## Common mistakes

- **No `set -euo pipefail`.** A failed `terraform apply` followed by a cheerful Helm install against nothing.
- **Trusting a wrapper's exit code.** A background run reported "exit code 0" because the last command in the pipeline was `tail`. The script itself had failed. See issue 13 in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md).
- **Assuming the script is idempotent because it ran once.** The second run found the certificate problem. Run it twice.
- **Unquoted paths.** Breaks the moment a folder has a space.
- **Hidden `\r` on Windows.** Strip it from every captured value.
- **Secrets on the command line or in logs.** `up.log` is in `.gitignore`; Terraform prints sensitive outputs as `(sensitive value)`.
- **Destructive scripts without confirmation or account check.**

## Beyond this project

- **CI/CD.** Running these steps automatically on every Git push. A typical pipeline: lint, test, build image, push, deploy. **GitHub Actions** is the planned tool.
- **OIDC from CI to AWS.** GitHub Actions can assume an IAM role using a short-lived token, the same idea as IRSA, so no AWS keys are stored in GitHub.
- **Makefiles and task runners.** `make up`, `make down`, `make test` give short, discoverable entry points.
- **ShellCheck.** A linter that finds Bash bugs. The earlier project ran it in CI.
- **Testing scripts.** `bats` for Bash, `pytest` with `moto` (a fake AWS) for boto3 code.
- **Scheduled automation.** Running `cost_guard.py` daily from a Kubernetes CronJob, EventBridge or cron, and sending the result to chat.
- **AWS Budgets.** A managed alert when spending crosses a threshold. Complements the script.
- **Pagination.** AWS list calls return one page at a time. `orphan_scan.py` reads only the first page, which is enough at this size; use boto3 paginators for large accounts.
- **Event-driven automation.** Lambda functions that react to events, such as stopping untagged instances.
- **GitOps.** Replacing imperative deploy scripts with a controller that syncs the cluster to Git.
- **Runbooks to automation.** Document a manual procedure, then script it step by step. This project's `up.sh` began as the manual steps in the earlier project's README.

## Check yourself

1. What does each part of `set -euo pipefail` do?
2. Why does `lib.sh` strip `\r` from command output?
3. List the five preflight checks in `up.sh`. What would each failure have cost if discovered later?
4. Why does `down.sh` delete the Ingress before running `terraform destroy`?
5. How does `cost_guard.py` stop a deploy? What mechanism connects the Python script to the Bash script?
6. Why is it valuable that `orphan_scan.py` is read-only and region-wide?
7. Which two changes to `up.sh` were made after real failures, and what did each failure teach?
8. Why is the Ansible step non-fatal while the Terraform step is fatal?

## References

- Bash reference manual: https://www.gnu.org/software/bash/manual/bash.html
- ShellCheck: https://www.shellcheck.net/
- boto3 quickstart: https://boto3.amazonaws.com/v1/documentation/api/latest/guide/quickstart.html
- GitHub Actions documentation: https://docs.github.com/en/actions
- OIDC between GitHub Actions and cloud providers: https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect
- AWS Budgets: https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html
- Argo CD (GitOps): https://argo-cd.readthedocs.io/en/stable/
