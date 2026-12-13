# Chapter 13: Reliability and debugging

## Why it exists

Deploying a system is the easy half. The harder question is whether it keeps working when traffic rises, when a pod dies, and when something breaks at 3 a.m. Reliability is not a feature you add; it is something you measure and test.

This chapter covers how reliability is defined, the two failure tests run on this platform, the one that found a real problem, and the debugging method used for every issue in the build.

## Core ideas

### SLI, SLO, error budget

| Term | Meaning | Example |
|------|---------|---------|
| **SLI** (indicator) | A measurement of how well the service is doing | Percentage of requests that return a non-5xx status |
| **SLO** (objective) | The target for that measurement | 99.9% over 30 days |
| **SLA** (agreement) | A contract with consequences if the target is missed | Refund if below 99.5% |
| **Error budget** | How much failure the SLO allows | 0.1% of requests may fail |

The error budget is the useful idea. 100% is not the goal: it is impossibly expensive and users cannot tell the difference. If your SLO is 99.9%, one request in a thousand may fail. While you have budget left, ship features. When it is spent, stop and fix reliability.

A feel for the numbers:

| Availability | Allowed downtime per 30 days |
|--------------|------------------------------|
| 99% | 7 hours 12 minutes |
| 99.9% | 43 minutes |
| 99.99% | 4 minutes 19 seconds |

Only 5xx responses count against the budget. A 4xx is the caller's mistake.

### The mechanisms that provide reliability here

| Threat | Mechanism | Chapter |
|--------|-----------|---------|
| A pod crashes | Deployment replaces it | 6 |
| A pod hangs | Liveness probe restarts it | 6 |
| A pod cannot reach the database | Readiness probe removes it from traffic | 3, 6 |
| Traffic rises | HPA adds pods | 6 |
| A node is drained | PDB keeps at least one pod up | 6 |
| A node dies | Pods spread across nodes; replacements start elsewhere | 6 |
| A bad schema change | Migration hook stops the release before new code starts | 8 |
| An AZ fails | Nodes span two AZs | 2 |

### Test it, do not assume it

Each row above is a claim. A claim you have not tested is a hope. The practice of deliberately breaking things to see what happens is called **chaos engineering**. The method:

1. State what you expect ("deleting a pod causes no failed requests").
2. Break the thing while sending real traffic.
3. Measure.
4. If the result differs from the expectation, you found something.

## Test 1: autoscaling

**Expectation:** under load, the HPA adds pods.

**Method:** a pod inside the cluster ran eight loops of requests against the Service. Meanwhile the HPA was sampled every 20 seconds.

![HPA under load](../screenshots/08-hpa.png)

**Reading the result:**

- Idle: `cpu: 2%/70%`, 2 replicas.
- First sample under load: `180%`, still 2 replicas. The HPA has not reacted yet. It checks about every 15 seconds.
- Next sample: `649%`, 4 replicas. It scaled to the maximum.
- After that: around `440%`, 4 replicas. Four pods share the load, so the average per pod dropped, but it is still far above the 70% target.

**What this tells you:**

- Autoscaling works, and reacts within about 40 seconds.
- `maxReplicas: 4` is a ceiling. At 440% the HPA wants roughly 25 pods and cannot have them. Under this load the service is saturated.
- The percentages are relative to the 100m CPU **request**. 649% means each pod averaged about 0.65 of a core.

**What it does not tell you:** whether users saw errors or slow responses during those 40 seconds. A proper load test records latency and error rate from the client side. Tools such as `k6`, `hey` or `locust` do that.

**Scale-down is slow on purpose.** After the load stops, the HPA waits about five minutes before removing pods. Removing them too eagerly would cause flapping.

## Test 2: pod failure, and the 502

**Expectation:** deleting one of several pods causes no failed requests.

**Method:** delete one pod, and immediately send one request per second through the load balancer.

![Pod kill](../screenshots/09-pod-kill.png)

**Result:** `200 502 200 200 200 200 200 200 200 200 200 200`. One failure in twelve. The replacement pod was running 20 seconds later.

The expectation was wrong. This is the most valuable finding in the project, because the system looked healthy by every other measure.

### Why it happens

Two things happen when a pod is deleted, and they are not coordinated:

```
t=0     kubectl delete pod
        ├─ Kubernetes sends SIGTERM to the container → uvicorn stops at once
        └─ Kubernetes removes the pod from the Service's endpoints
              └─ the load balancer controller notices
                    └─ it tells AWS to deregister the target
                          └─ the ALB stops sending traffic (a few seconds later)

t=0 to ~3s   the ALB still sends requests to an IP where nothing is listening → 502
```

The ingress uses target type `ip`, so the ALB talks to pod IPs directly (Chapter 7). The process dies in milliseconds. The ALB learns about it seconds later. Any request routed to that pod in between gets `502 Bad Gateway`, which means "I am a proxy and the server behind me did not answer properly".

The self-healing worked. The **hand-off** did not.

### The fix (not yet applied)

Make the pod keep serving until the load balancer has stopped sending:

```yaml
spec:
  terminationGracePeriodSeconds: 45
  containers:
    - name: api
      lifecycle:
        preStop:
          exec:
            command: ["sleep", "15"]
```

A `preStop` hook runs *before* `SIGTERM` is sent. Sleeping for 15 seconds keeps the old pod answering while deregistration completes. `terminationGracePeriodSeconds` must be longer than the sleep, or Kubernetes kills the pod mid-wait.

Three more pieces make it complete:

- **A shorter deregistration delay** on the ALB target group, set by an Ingress annotation, so draining finishes inside the sleep.
- **Pod readiness gates.** The controller can hold a new pod "not ready" until the ALB reports it healthy. This protects rollouts, where the opposite race exists: old pods removed before new ones are registered.
- **Graceful shutdown in the app.** On `SIGTERM`, finish in-flight requests before exiting. Uvicorn does this by default.

After applying it, rerun the same test and expect twelve `200`s. A fix is not done until the test that found the problem passes.

### What the lesson is

"The pod came back in 20 seconds" and "no user saw an error" are different statements. The first is about the system; the second is about the user. SLOs are written from the user's side, so tests must be too.

## The debugging method

Every problem in this build was solved the same way. The full log is in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md).

### 1. Find the layer

The stack has layers: infrastructure, image, release, controller, application, log pipeline. The step name in `up.log` tells you which one failed:

```bash
grep -nE "^==>|Error" up.log | tail
```

### 2. Read the first real error, not the summary

Helm said:

```
Error: failed pre-install: resource Job/app/incident-desk-migrate not ready. status: Failed
```

That says *what* failed. The *why* was one level down:

```bash
kubectl -n app logs job/incident-desk-migrate
```

```
ModuleNotFoundError: No module named 'app'
```

![Debugging the migration](../screenshots/11-debug-migration.png)

Always dig until you reach the message written by the thing that actually broke.

### 3. The standard command sequence

For any workload that is not behaving:

| Order | Command | Tells you |
|-------|---------|-----------|
| 1 | `kubectl -n <ns> get pods` | Status: `Pending`, `CrashLoopBackOff`, `ImagePullBackOff`, `Error` |
| 2 | `kubectl -n <ns> describe pod <pod>` | Events: scheduling, image pull, probe failures, OOM kills |
| 3 | `kubectl -n <ns> logs <pod>` | What the application said |
| 4 | `kubectl -n <ns> logs <pod> --previous` | What the previous, crashed container said |
| 5 | `kubectl -n <ns> get events --sort-by=.lastTimestamp` | Everything recent in the namespace |
| 6 | `helm -n <ns> status <release>` and `history` | State of the release |

What each pod status usually means:

| Status | Usual cause |
|--------|-------------|
| `Pending` | No node has room, or the quota is reached |
| `ImagePullBackOff` | Wrong image name or tag, or no permission to pull |
| `CrashLoopBackOff` | The process starts and exits repeatedly. Read `logs --previous` |
| `OOMKilled` | Memory limit exceeded |
| `Running` but `0/1` ready | Readiness probe failing. Here that means the database is unreachable |
| `Error` (on a Job) | The command exited non-zero |

### 4. Reproduce locally

The migration failure was reproduced on a laptop in under a minute:

```bash
docker run --rm -e DATABASE_URL=sqlite+pysqlite:////tmp/x.db <image> alembic upgrade head
```

No cluster, no 25-minute wait. Always look for the smallest environment that shows the problem.

### 5. Form a hypothesis from what changed

The webhook error appeared on the second run and not the first. So: what did the second run do differently? The log showed the load balancer controller at `REVISION: 2`. It had been upgraded. An upgrade regenerates its certificate. That explained an `x509` error.

"What changed between working and not working?" is the most productive question in debugging.

### 6. Fix the cause, in the code

Each manual fix was followed by a change to the source or the script, and then a full rerun. Restarting the controller by hand fixed that cluster. Changing `up.sh` fixed every future cluster.

### 7. Verify the outcome, not the exit code

One run exited `0` while OpenSearch was rejecting log records. It was found only because the verification step searched for a specific log line and then read Fluent Bit's own logs. Check that the thing you wanted actually happened.

## Writing it down: postmortems

After an incident, a **postmortem** records what happened so the organisation learns. Good ones are **blameless**: they ask what in the system allowed the mistake, not who made it. A standard shape:

| Section | Content |
|---------|---------|
| Summary | One paragraph |
| Impact | Who was affected, for how long |
| Timeline | What happened and when |
| Root cause | The underlying reason |
| Detection | How it was noticed, and how it could be noticed sooner |
| Resolution | What fixed it |
| Action items | Changes to prevent a repeat, each with an owner |

Each entry in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md) is a small postmortem: symptom, debugging, fix, lesson.

## See it yourself

Run both tests. Commands are in section 7 of [TESTING.md](../TESTING.md).

Then find the 502 in the logs. It will **not** be in the application logs, because the request never reached a pod. It was generated by the load balancer. That is a lesson in itself: application logs cannot show failures that happen before the application. ALB access logs or ALB metrics in CloudWatch would.

Search Dashboards for what the app did see during the test:

![App logs](../screenshots/21-dashboards-app-logs.png)

More experiments:

| Break this | Expect | Look at |
|------------|--------|---------|
| Deploy a tag that does not exist | `ImagePullBackOff`; old pods keep serving | `kubectl describe pod` |
| Change `DB_PASSWORD` in the Secret and restart pods | New pods never become ready; old pods keep serving | `/readyz`, `kubectl get pods` |
| Drain a node | Pods move one at a time because of the PDB | `kubectl get pods -o wide -w` |
| Scale the Deployment to 0 | The HPA restores `minReplicas` | `kubectl get hpa` |

The second one shows why readiness probes matter: a bad config never takes traffic, and the rollout stops instead of replacing every healthy pod.

## Common mistakes

- **Declaring a system reliable because it deployed.**
- **Measuring recovery from the system's side only.** Send real requests during the test.
- **Stopping at the first error message.**
- **Fixing the cluster by hand and not the code.** The problem returns on the next deploy.
- **No timeouts.** A step that waits forever is worse than one that fails. The migration Job has `activeDeadlineSeconds`; the script's waits all have limits.
- **Alerting on causes instead of symptoms.** "CPU is high" is not a user problem. "Error rate is above 1%" is.

## Beyond this project

- **Chaos engineering tools.** Chaos Mesh, Litmus and AWS Fault Injection Service inject failures on a schedule.
- **Load testing tools.** `k6`, `locust`, `hey`, `vegeta`. They report latency percentiles and error rates.
- **Latency percentiles.** p50 is the typical request; p99 is the slowest 1%. Averages hide the bad cases.
- **Burn-rate alerts.** Alert when the error budget is being spent too fast. The earlier project had these in Prometheus.
- **Incident response roles.** Incident commander, communications lead, operations lead. PagerDuty and Opsgenie handle on-call paging.
- **Deployment strategies.** Rolling (used here), blue-green (two full environments, switch traffic), canary (send a small share to the new version first). Argo Rollouts and Flagger automate the last two.
- **Circuit breakers, retries with backoff, timeouts.** Patterns that stop one failing service from taking others down.
- **Capacity planning.** Deciding `maxReplicas` and node count from measured load.
- **Disaster recovery.** RPO (how much data you can lose) and RTO (how long you can be down). This project's RTO from nothing is about 30 minutes: the time `up.sh` takes.
- **Game days.** Scheduled exercises where a team practises handling a simulated incident.

## Check yourself

1. Define SLI, SLO and error budget. Why is 100% not the target?
2. A service has a 99.9% SLO. How much downtime is allowed in 30 days?
3. In the HPA test, why did the first sample show 180% with still only 2 replicas?
4. The HPA stayed at 4 pods with CPU at 440%. What does that tell you?
5. Explain, step by step, why deleting a pod caused one `502`.
6. What does a `preStop` sleep do, and which other setting must be larger than it?
7. Why will you not find the `502` in the application logs?
8. A pod shows `CrashLoopBackOff`. Which three commands do you run, in order?
9. What question led to the cause of the webhook `x509` error?
10. What makes a postmortem "blameless", and why does that matter?

## References

- Google SRE book, chapters on SLOs, monitoring and postmortems: https://sre.google/sre-book/table-of-contents/
- The Site Reliability Workbook: https://sre.google/workbook/table-of-contents/
- Kubernetes pod lifecycle and termination: https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/
- Graceful shutdown in Kubernetes: https://learnk8s.io/graceful-shutdown
- Debugging applications in Kubernetes: https://kubernetes.io/docs/tasks/debug/debug-application/
- AWS Load Balancer Controller (readiness gates, deregistration delay): https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/
- Horizontal Pod Autoscaling: https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/
- Principles of Chaos Engineering: https://principlesofchaos.org/
