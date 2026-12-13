# Issues hit during the build, and how each was debugged

A log of every problem from the first `terraform validate` to a working platform on 2026-11-16. Each entry has the symptom, how the cause was found, the fix, and the lesson.

The platform needed four runs of `scripts/up.sh` before it finished cleanly. Infrastructure (48 Terraform resources) applied on the first run; every failure after that was in the deploy layer.

## Summary

| # | Stage | Symptom | Root cause | Status |
|---|-------|---------|------------|--------|
| 1 | `terraform validate` | `expected tls_security_policy to be one of [...]` | Wrong enum value for the OpenSearch TLS policy | Fixed |
| 2 | Shell on Windows | `ParameterNotFound` for an SSM parameter that exists | Git Bash rewrote the leading `/` into a Windows path | Fixed |
| 3 | Shell on Windows | Risk: `terraform.exe -chdir=/d/...` cannot find the directory | Path conversion disabled, so Unix-style paths reach Windows binaries unchanged | Fixed before first run |
| 4 | Ansible | Connection plugin name out of date | `aws_ssm` moved from `community.aws` to `amazon.aws` | Fixed |
| 5 | Run 1, Helm | `Job/app/incident-desk-migrate ... Job Failed. failed: 4/1` | `ModuleNotFoundError: No module named 'app'` in Alembic | Fixed |
| 6 | Run 2, Helm | `x509: certificate signed by unknown authority` from webhook `mservice.elbv2.k8s.aws` | Re-running the Load Balancer Controller chart issued a new webhook certificate | Fixed |
| 7 | After run 3 | Fluent Bit `mapper_parsing_exception ... field [app.status] of type [long]` | Same log field name used with two data types | Fixed |
| 8 | Run 4 | `Error: failed to update the following repositories` | Transient network failure fetching Helm repo indexes | Fixed with retry |
| 9 | Resilience test | One `502` in 10 requests after deleting a pod | No graceful drain between ALB and pod | Open |
| 10 | Verification | OpenSearch cluster health `yellow` | Replica shards cannot be placed on a single node | Open, expected |
| 11 | Local validation | `kubectl apply --dry-run=client` failed with `no such host` | kubeconfig pointed at a cluster deleted weeks ago | Understood |
| 12 | Cost check | `AccessDeniedException ... User not enabled for cost explorer access` | Cost Explorer is not enabled for IAM users on this account | Worked around |
| 13 | Process | Background job reported "exit code 0" while `up.sh` had failed | The exit code was that of the last command in the pipeline, not of the script | Understood |
| 14 | Account audit | Unknown resource burning credits | An unrelated OpenSearch domain `obs-testing` (`r6g.large.search`, 100 GB) | Reported, owner's call |

---

## 1. Terraform: invalid OpenSearch TLS policy

**Symptom**

```
Error: expected tls_security_policy to be one of ["Policy-Min-TLS-1-0-2019-07" "Policy-Min-TLS-1-2-2019-07" ...], got Tls-1-2-2019-07
```

**Debugging:** `terraform init -backend=false` followed by `terraform validate` runs entirely offline and checks every argument against the provider schema. The error message listed the valid values.

**Fix:** `tls_security_policy = "Policy-Min-TLS-1-2-2019-07"` in `terraform/platform/opensearch.tf`.

**Lesson:** validate before plan, plan before apply. This cost seconds instead of failing 20 minutes into an apply.

## 2. Git Bash rewrites arguments that start with a slash

**Symptom**

```
aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64
An error occurred (ParameterNotFound) when calling the GetParameter operation
```

**Debugging:** the parameter is a public AWS one and certainly exists. On Git Bash (MSYS), any argument beginning with `/` is converted to a Windows path such as `C:/Program Files/Git/aws/service/...` before the program sees it.

**Fix:** `export MSYS_NO_PATHCONV=1` and `export MSYS2_ARG_CONV_EXCL="*"` at the top of `scripts/lib.sh`. In Terraform the AMI is read through a `data "aws_ssm_parameter"` block, which is not affected.

**Lesson:** on Windows, suspect the shell before the cloud API when a path-like argument "does not exist".

## 3. Windows binaries need Windows paths

**Symptom (predicted, caught in review before the first run):** with path conversion disabled by fix 2, `terraform -chdir="/d/Coding/..."`, `docker build "/d/Coding/..."` and `python /d/Coding/...` receive a Unix-style path that `terraform.exe`, Docker Desktop and `python.exe` cannot resolve.

**Fix:** compute the project root with `pwd -W`, which prints `D:/Coding/...`, and fall back to `pwd` on Linux and macOS:

```bash
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"
```

The same form is used for the Docker volume mounts in `scripts/ansible.sh`.

**Verification:** `source scripts/lib.sh; echo $ROOT` printed `D:/Coding/New SRE Project`.

**Lesson:** fixing one cross-platform problem can create its opposite. Decide on one path form and use it everywhere.

## 4. Ansible SSM connection plugin was renamed

**Symptom:** none at runtime. Found while checking the Ansible image:

```
ansible-doc -t connection community.aws.aws_ssm
> CONNECTION amazon.aws.aws_ssm
```

**Debugging:** `ansible-doc` resolved the old name to a plugin that now lives in the `amazon.aws` collection. The inventory run also printed a deprecation warning for the `tags` host variable.

**Fix:** `ansible_connection: amazon.aws.aws_ssm` in `ansible/playbook.yml`.

**Lesson:** build the tooling image and run `--syntax-check` and `ansible-doc` locally before there is a host to connect to.

## 5. Migration Job: `No module named 'app'`

**Symptom (run 1)**

```
Error: failed pre-install: resource Job/app/incident-desk-migrate not ready. status: Failed, message: Job Failed. failed: 4/1
```

**Debugging**

1. `kubectl -n app get pods` showed four `incident-desk-migrate-*` pods in `Error`.
2. `kubectl -n app logs job/incident-desk-migrate` gave the traceback:

```
File "/srv/migrations/env.py", line 4, in <module>
    from app.db import Base, database_url
ModuleNotFoundError: No module named 'app'
```

3. The `alembic` console script does not add the working directory to `sys.path`, unlike `python -m`. The API container worked because `uvicorn app.main:app` does.

**Fix:** `prepend_sys_path = .` in `app/alembic.ini`.

**Verification before redeploying:** built the image locally and ran `docker run --rm -e DATABASE_URL=sqlite+pysqlite:////tmp/x.db <image> alembic upgrade head`. It exited 0.

**Why the unit tests missed it:** pytest runs from `app/` with that directory on the path, and the tests create tables with `Base.metadata.create_all`, not Alembic.

**Lesson:** test the exact command the container will run, inside the container. The hook design did its job: the release stopped before any application pod started against an empty schema.

## 6. Load Balancer Controller webhook: certificate signed by unknown authority

**Symptom (run 2)**

```
Error: UPGRADE FAILED: failed to create resource: ... Kind=Service: Internal error occurred:
failed calling webhook "mservice.elbv2.k8s.aws": ... tls: failed to verify certificate:
x509: certificate signed by unknown authority (... candidate authority certificate "aws-load-balancer-controller-ca")
```

**Debugging**

1. The migration had passed this time, so the failure was new and later in the release: creating the `Service`.
2. The error names a mutating webhook owned by the AWS Load Balancer Controller, not the application chart.
3. Run 1 installed the controller (revision 1). Run 2 executed `helm upgrade --install` again and the log showed `REVISION: 2`. The chart generates a new CA and serving certificate on each upgrade. The API server then held the new CA bundle while the running controller pods still served the old certificate.

**Fix**

- Immediate: `kubectl -n kube-system rollout restart deployment/aws-load-balancer-controller`, then wait for the rollout.
- Permanent, in `scripts/up.sh`: install the controller only when the release is not already `deployed`, and always wait on `kubectl rollout status` before installing anything that creates a Service or Ingress.

**Lesson:** "idempotent" has to be proven by running the script twice. The first run never exercises the rerun path.

## 7. OpenSearch rejects log records: field type conflict

**Symptom (found while verifying log flow after run 3)**

```
[error] [output:opensearch:opensearch.0] bulk response reported errors: 1/3 items failed,
first error: status=400 type='mapper_parsing_exception'
reason='failed to parse field [app.status] of type [long] ... Preview of field's value: 'resolved''
```

**Debugging**

1. `kubectl -n logging logs ds/fluent-bit | grep -iE "error|warn"` showed the rejection. `Trace_Error On` in the Fluent Bit output is what made the full reason visible.
2. The request log line writes `status` as a number (HTTP status, `201`). The "incident updated" line wrote `status` as text (`"resolved"`). OpenSearch fixed the mapping as `long` from the first document it saw, then rejected the text value.
3. The failed record was retried forever, since it could never succeed.

**Fix:** renamed the field to `incident_status` in `app/app/main.py`, rebuilt and redeployed.

**Verification:** `kubectl -n logging logs ds/fluent-bit --since=20s | grep -ci '\[error\]'` returned `0` after a status change through the API.

**Lesson:** in a schema-on-write log store, a field name must keep one type across every log line. Agree on field names the way you would agree on an API contract.

## 8. Helm repository update failed

**Symptom (run 4)**

```
Error: failed to update the following repositories: [https://fluent.github.io/helm-charts https://aws.github.io/eks-charts]
```

**Debugging:** ran `helm repo update` by hand straight away. Both repositories updated successfully, so the failure was transient.

**Fix:** `scripts/up.sh` retries the update three times with a 10-second pause, and stops with a clear message if all three fail.

**Lesson:** any step that calls the public internet in a 30-minute script needs a retry, or one blip wastes the whole run.

## 9. One `502` when a pod is deleted (open)

**Symptom:** during the pod-kill test, 10 requests one second apart returned `502 200 200 200 200 200 200 200 200 200`.

**Cause:** the ingress uses target type `ip`, so the ALB sends traffic straight to pod IPs. When a pod is deleted, Kubernetes stops the container at once, while the ALB takes a few seconds to deregister the target. Requests in that window reach a pod that is gone.

**Planned fix:** a `preStop` hook that sleeps for 10 to 15 seconds, a matching `terminationGracePeriodSeconds`, a shorter ALB deregistration delay, and pod readiness gates for rollouts.

**Lesson:** a replacement pod appearing quickly is not the same as zero failed requests. Measure with real traffic.

## 10. OpenSearch cluster health is yellow (open, expected)

**Symptom:** `_cluster/health` returns `"status":"yellow"`.

**Cause:** indices are created with one replica per shard, and a replica cannot live on the same node as its primary. The domain has one node.

**Planned fix:** an index template for `logs-*` with `number_of_replicas: 0`, added to `os_bootstrap.py`.

## 11. Client-side dry run failed with `no such host`

**Symptom**

```
kubectl apply --dry-run=client -f render.yaml
... lookup <cluster-id>.gr7.ap-south-1.eks.amazonaws.com: no such host
```

**Cause:** even a client-side dry run downloads the OpenAPI schema from the current cluster. The kubeconfig still pointed at the EKS cluster from the earlier project, which no longer exists.

**Resolution:** `helm lint` and `helm template` do not need a cluster and were used for pre-deploy checks. The stale context can be removed with `kubectl config delete-context`.

## 12. Cost Explorer access denied

**Symptom**

```
An error occurred (AccessDeniedException) when calling the GetCostAndUsage operation: User not enabled for cost explorer access
```

**Workaround:** the Free Tier API (`aws freetier get-account-plan-state`, served from `us-east-1`) returns the plan type, remaining credits and plan end date. `automation/cost_guard.py` uses that.

## 13. A green status that was not green

**Symptom:** the background task for run 1 reported "exit code 0", but the platform was not working.

**Cause:** the command was `up.sh > up.log; echo "EXIT $?" >> up.log; tail up.log`. The reported code belonged to `tail`. The real result, `EXIT 1`, was inside the log.

**Lesson:** read the script's own exit code and its last lines of output. Do not trust the status of a wrapper.

## 14. A resource nobody was tracking

**Finding:** `automation/orphan_scan.py` reported `OpenSearch domain: obs-testing r6g.large.search x1` before this project had created anything. It is a public-endpoint domain with 100 GB of storage, unrelated to this project, and far larger than the `t3.small.search` this project uses.

**Action:** reported to the account owner. Not deleted, because it was not created by this project.

**Lesson:** run a region-wide billing scan before starting work in a credit-limited account, not only after teardown.

---

## Debugging method that worked

1. **Find the layer.** Terraform, image, Helm hook, controller, application, log pipeline. The step name in `up.log` (`==> ...`) narrows it at once.
2. **Read the first real error, not the last line.** Helm's "Job Failed" was a summary; the traceback was in the pod log.
3. **Standard command sequence for a failing workload:**

```bash
kubectl -n <ns> get pods
kubectl -n <ns> describe pod <pod>
kubectl -n <ns> logs <pod> --previous
kubectl -n <ns> get events --sort-by=.lastTimestamp
helm -n <ns> status <release>
helm -n <ns> history <release>
```

4. **Reproduce locally where possible.** The Alembic failure was reproduced and fixed with `docker run` in under a minute, with no cloud round trip.
5. **Fix the script, not only the cluster.** Each manual fix was followed by a change to `up.sh` or the source, then a full rerun to prove it.
6. **Verify the outcome, not the exit code.** Log delivery was checked by searching OpenSearch for a specific log line, which is how issue 7 was found after a run that exited 0.

## Quick reference: symptom to first command

| Symptom | First command |
|---------|---------------|
| `up.sh` stops | `grep -nE "^==>\|Error" up.log \| tail` |
| Helm hook Job failed | `kubectl -n app logs job/incident-desk-migrate` |
| Pods not ready | `kubectl -n app describe pod <pod>` then check the `incident-desk-db` secret |
| Ingress has no address | `kubectl -n kube-system logs deploy/aws-load-balancer-controller --tail=50` |
| Webhook x509 error | `kubectl -n kube-system rollout restart deploy/aws-load-balancer-controller` |
| No logs in OpenSearch | `kubectl -n logging logs ds/fluent-bit --tail=100 \| grep -iE "error\|403"` |
| `403` from OpenSearch in Fluent Bit | Check the role mapping: section 5.3 of `TESTING.md` |
| Ansible cannot reach the host | `aws ssm describe-instance-information --region ap-south-1` and confirm `PingStatus` is `Online` |
| `terraform destroy` stalls on the VPC | A load balancer or its security group still exists: `aws elbv2 describe-load-balancers --region ap-south-1` |
