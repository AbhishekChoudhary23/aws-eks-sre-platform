# Interview script: Incident Desk

How to present this project to an interviewer. It gives you words to say, the screenshot to show at each point, and prepared answers to the questions that follow.

The words are a starting point. Say them in your own voice. An interviewer can tell a memorised paragraph from understanding within one follow-up question, so use the [learning guide](learning/00-README.md) until you can explain each part without this page.

## Before the interview

- [ ] Open `docs/screenshots/` in an image viewer, in file order. Have `00-architecture.png` first.
- [ ] Have the repository open in a browser or editor.
- [ ] Say the two-minute pitch aloud three times.
- [ ] Be able to draw the architecture on a whiteboard from memory.
- [ ] Know the numbers table at the end of this document.
- [ ] Decide how you will describe your use of AI tools (see "Hard questions").

## Rules for the whole conversation

1. **Lead with the problem, then the tool.** "Pods need AWS permissions without sharing them, so I used IRSA", not "I used IRSA".
2. **Give the trade-off every time.** "One NAT gateway saves money and costs AZ resilience."
3. **Volunteer what broke.** Failure stories are what make you memorable.
4. **Name your gaps before they do.** It reads as judgement.
5. **Say "I don't know" when you don't.** Then say how you would find out.
6. **Never claim what you did not do.** This document marks what was tested and what was not.

---

## The 30-second pitch

Use when asked "tell me about a project" and time is short.

> "I built a small production-style platform on AWS called Incident Desk. It's a Python API on EKS with a PostgreSQL database on RDS, centralised logging through Fluent Bit into OpenSearch, and a hardened ops host managed by Ansible. All fifty AWS resources are in Terraform, and the whole thing comes up with one script and tears down with another. It took four runs to get a clean deploy, and I documented every failure. I then load-tested it and killed pods under traffic, which exposed a real gap in how pods drain from the load balancer."

Stop there. The last sentence is a hook; let them ask.

---

## The two-minute pitch

**Show: `00-architecture.png`**

![Architecture](screenshots/00-architecture.png)

> "The goal was one project that uses each major SRE tool for a real job, on an AWS Free-plan account with about a hundred and fifty dollars of credits. That constraint shaped the design: on that plan the account closes when credits run out, so everything had to be cheap to destroy and rebuild.
>
> The application is a FastAPI service for tracking incidents, backed by PostgreSQL. I kept it simple on purpose, because the platform is the point.
>
> Starting from the left of the diagram: one script on my laptop drives everything. Terraform builds the network, the EKS cluster, the RDS database, an OpenSearch domain and an ops host. Docker builds the image and pushes it to ECR. Helm deploys the app, and it runs the database migration as a pre-upgrade hook so new code never starts against an old schema. Ansible then configures the ops host over AWS Systems Manager, so that host has no SSH key, no public IP and no inbound firewall rules.
>
> Everything that holds code or data is in private subnets. The only things in public subnets are the load balancer and a NAT gateway.
>
> For logs, the app writes JSON to stdout, Fluent Bit ships it to OpenSearch, and it authenticates with an IAM role bound to its service account, so there's no password anywhere in that path.
>
> Once it was running I tested it. Autoscaling took it from two to four pods under load. Then I deleted a pod while sending traffic, expecting zero errors, and got one 502. That turned out to be a race between pod shutdown and load balancer deregistration, which I can walk through."

---

## The five-minute walkthrough

Use when they say "walk me through it". One screenshot per beat. Move on when they stop asking questions about a beat.

### Beat 1: one command

**Show: `12-up-finished.png`**

![up.sh](screenshots/12-up-finished.png)

> "This is the end of the deploy script. Before it creates anything it runs five preflight checks: the tools exist, I'm in the right AWS account, Docker is running, the vCPU quota is enough, and there are credits left. It finishes with a smoke test through the load balancer, so 'success' means a real request worked, not just that commands returned.
>
> From nothing it takes about thirty minutes, mostly waiting for EKS and OpenSearch. When infrastructure already exists a redeploy takes about four."

### Beat 2: the cluster

**Show: `01-cluster.png`**

![Cluster](screenshots/01-cluster.png)

> "Two nodes in private subnets across two availability zones. Three namespaces: the app, logging, and system components. The API runs with a non-root user, a read-only filesystem and all Linux capabilities dropped."

### Beat 3: infrastructure as code

**Show: `03-terraform.png`**

![Terraform](screenshots/03-terraform.png)

> "Forty-eight resources in the platform stack and a plan that reports no changes, meaning the real infrastructure matches the code. I split Terraform into two stacks. A tiny one holds the image repository and survives teardown. The big one holds everything expensive and gets destroyed after each session. State is in S3 with locking."

### Beat 4: the database

**Show: `14-database-data.png`, then `15-database-rds.png`**

![Database](screenshots/14-database-data.png)

> "The database isn't reachable from my laptop, so I query it from a throwaway psql pod that reads its credentials from the same Kubernetes Secret the app uses. The third query here shows connection pools: each API pod holds five connections, listed by pod IP."

![RDS](screenshots/15-database-rds.png)

> "TLS 1.3 in transit, encrypted at rest, not public, and the app's user isn't a superuser."

### Beat 5: logs

**Show: `21-dashboards-app-logs.png`**

![Logs](screenshots/21-dashboards-app-logs.png)

> "Because the app logs JSON, each field is searchable: method, path, status, duration. Fluent Bit adds the pod name. I can ask for every request with status four hundred or above, which only works because status is stored as a number. That detail bit me, and I'll come back to it."

### Beat 6: testing it

**Show: `08-hpa.png`**

![HPA](screenshots/08-hpa.png)

> "Load test. CPU went to about six hundred and fifty percent of the request and the autoscaler went from two to four pods, which is the maximum I set. It stayed around four hundred and forty percent afterwards, so at that load the service is saturated. That tells me the ceiling is doing its job as a cost limit, and that I'd need more capacity for real traffic at that level."

**Show: `09-pod-kill.png`**

![Pod kill](screenshots/09-pod-kill.png)

> "This is the one I find most interesting. I deleted a pod and sent a request every second. I expected all two-hundreds. I got one 502. The replacement was up in twenty seconds, so by Kubernetes' own measure everything was fine. From a user's point of view, a request failed."

Pause. They will ask why. Go to Story 1.

### Beat 7: configuration management

**Show: `10-ansible.png`**

![Ansible](screenshots/10-ansible.png)

> "This is the second run of the Ansible playbook. Zero changes. That's how I know it's idempotent. It finds the host through a dynamic inventory by tag, and connects over SSM, not SSH."

### Close

> "The documentation has the architecture decisions with trade-offs, a test guide, and a log of all fourteen issues with how each was debugged. The next things I'd do are fix the 502, add HTTPS, and move deploys into a pipeline."

---

## Failure stories

Have three ready. Each follows the same shape: what I expected, what happened, how I found the cause, what I changed, what I learned.

### Story 1: the 502 on pod deletion

**Show: `09-pod-kill.png`**

> "**Expectation:** with several replicas, deleting one pod causes no failed requests.
>
> **What happened:** one 502 out of twelve requests.
>
> **Cause:** the ingress uses IP targets, so the load balancer sends traffic straight to pod IPs. When a pod is deleted, two things happen in parallel and aren't coordinated. Kubernetes sends SIGTERM and the process exits in milliseconds. Separately, the load balancer controller notices and deregisters the target, which takes a few seconds. In that window the load balancer still routes to an address where nothing is listening.
>
> **Fix:** a preStop hook that sleeps for about fifteen seconds, so the pod keeps serving while it's deregistered, with a termination grace period longer than the sleep. Plus a shorter deregistration delay and pod readiness gates for the equivalent race during rollouts.
>
> **Status:** I've diagnosed it and documented the fix. I haven't applied it yet.
>
> **Lesson:** 'the pod recovered in twenty seconds' and 'no user saw an error' are different claims. I measure from the user's side now."

If you have applied the fix by the time of the interview, replace the status line with the new test result.

Likely follow-up: *"Would you find that 502 in your application logs?"*

> "No. The request never reached a pod; the load balancer generated the 502. I'd need ALB access logs or the load balancer's 5xx metric in CloudWatch. It's a good example of why application logs alone aren't enough."

### Story 2: the migration that passed tests and failed in the cluster

**Show: `11-debug-migration.png`**

![Migration failure](screenshots/11-debug-migration.png)

> "**What happened:** the first deploy failed. Helm reported that the migration Job had failed, four attempts.
>
> **How I found it:** Helm's message was only a summary. I listed the pods, saw four in Error, and read the Job's logs. The real error was a Python `ModuleNotFoundError` for my own package.
>
> **Cause:** the `alembic` command doesn't put the working directory on Python's import path. My unit tests passed because pytest does, and because the tests created tables directly instead of running Alembic.
>
> **Fix:** one line in the Alembic config. Before redeploying, I reproduced the failure and the fix locally by running the exact container command in Docker, which took under a minute instead of a cloud round trip.
>
> **Lesson:** test the command the container actually runs, in the container. And the hook design worked as intended: the release stopped before any application pod started against an empty database."

### Story 3: the script that wasn't idempotent

> "**What happened:** after fixing the migration I reran the deploy script. It failed somewhere new: creating a Service was rejected with an x509 certificate error from a webhook.
>
> **How I found it:** the question I asked was 'what's different about the second run?'. The webhook belongs to the AWS Load Balancer Controller. The log showed that release at revision two. My script had upgraded it, and that chart generates a new certificate on every upgrade. The API server had the new certificate authority while the running pods still served the old certificate.
>
> **Fix:** restarting the controller fixed that cluster. Then I changed the script to install the controller only when it isn't already deployed, and to wait for its rollout before installing anything that creates a Service.
>
> **Lesson:** a script isn't idempotent until you've run it twice. The first run never exercises the rerun path."

### Story 4 (shorter): the log field with two types

**Show: `22-dashboards-errors.png`**

> "A deploy exited successfully, but when I verified by searching for a specific log line, some were missing. Fluent Bit's logs showed OpenSearch rejecting records with a mapping error. I'd logged a field called `status` as a number in request logs and as text in business logs. OpenSearch fixes a field's type the first time it sees it. I renamed one field. The lesson is that log field names are a contract, like an API, and that an exit code of zero isn't verification."

---

## Deep-dive questions by topic

Short answers. Expand only if asked.

### Architecture and design

**Why EKS and not ECS or plain EC2?**
> "Kubernetes gives me self-healing, autoscaling and rolling updates as built-in behaviour, and it's portable. EKS takes away running the control plane. ECS would be simpler and a fair choice for one service; I chose EKS because Kubernetes was what I wanted to learn deeply."

**Why managed OpenSearch instead of running Elasticsearch in the cluster?**
> "Two eight-gigabyte nodes don't have room for a search cluster next to the workloads. Managed costs a few cents more per hour and adds about fifteen minutes to a cold start. In exchange I got to implement IAM-signed log shipping and fine-grained access control."

**Why is the cluster torn down after each session?**
> "Cost. It's about forty-nine cents an hour, roughly twelve dollars a day. It also forced the automation to be reliable, because I run it constantly."

**What would you change for production?**
> "Multi-AZ RDS with backups and deletion protection. A NAT gateway per AZ. Three OpenSearch nodes. HTTPS and authentication on the API. Secrets in Secrets Manager. Network policies. Metrics and alerting. And deploys from a pipeline, not a laptop."

### Terraform

**What is state and why is it remote?**
> "State maps resources in code to real IDs in AWS. It's how Terraform knows what already exists. Remote in S3 so it isn't lost with a laptop, locked so two applies can't corrupt it, encrypted because it contains generated passwords."

**How do you handle a resource Terraform doesn't know about?**
> "I have one: the load balancer is created by a controller inside the cluster. The teardown script deletes the Ingress and waits for the load balancer to disappear before running destroy, otherwise the VPC deletion hangs."

**Why two stacks?**
> "Different lifetimes. The image repository should survive teardown; everything else shouldn't. It also limits the damage one mistake can do."

### Kubernetes

**Liveness versus readiness?**
> "Liveness answers 'should this be restarted?' and only checks the process. Readiness answers 'can it take traffic?' and checks the database. If liveness checked the database, a database outage would restart every pod in a loop and help nothing."

**Why does the Deployment have no replica count?**
> "The autoscaler owns it. If the Deployment set it too, each deploy would reset the count and fight the HPA."

**How does a pod get AWS permissions?**
> "IRSA. The cluster has an OIDC issuer registered in IAM. The role's trust policy allows only one specific service account, by its subject claim. EKS injects a token into the pod, the AWS SDK exchanges it for temporary credentials. So Fluent Bit can write to OpenSearch and nothing else in the cluster can."

**What does the PodDisruptionBudget do?**
> "Limits how many pods can be down during voluntary disruptions like a node drain. It doesn't help with crashes."

### Helm

**Why a hook for the migration instead of an init container?**
> "An init container runs in every pod, so four replicas would race four migrations. A pre-upgrade hook runs once per release, and if it fails the release stops before any new pod starts."

**Does `helm rollback` undo the migration?**
> "No. It restores Kubernetes objects only. So migrations have to be backward compatible: add first, switch code, remove later."

### Ansible

**Why Ansible when you have Terraform?**
> "Terraform creates the machine. Ansible configures what's on it. Different jobs."

**How do you know the playbook is idempotent?**
> "I ran it twice. The second run reported zero changes. Where I had to use raw commands I added `creates` or `changed_when` so they report honestly."

**Why SSM instead of SSH?**
> "No inbound port, no key to manage, no public IP, access through IAM, and sessions are logged. The host's security group has no inbound rules at all."

### Observability

**Walk me through a log line's journey.**
> "The app writes JSON to stdout. The container runtime writes that to a file on the node. Fluent Bit runs on every node as a DaemonSet, tails those files, adds pod metadata from the Kubernetes API, and sends it to OpenSearch over HTTPS signed with SigV4. It lands in a daily index, and a lifecycle policy deletes indices after three days."

**Your OpenSearch cluster is yellow. Is that a problem?**
> "Expected here. One node can't hold replica shards, because a replica must be on a different node from its primary. No data is missing; there's just no redundancy. An index template with zero replicas would turn it green."

**What's missing from your observability?**
> "Metrics and traces. I have logs only. I'd add Prometheus for request rate, error rate and latency, with an alert on error rate, and load balancer metrics for failures that never reach a pod."

### Security

**How is the database protected?**
> "Layers. No public address, private subnets, a security group that only admits the cluster nodes and the ops host, a password, TLS in transit, encryption at rest, and a non-superuser account."

**What are the biggest security gaps?**
> "The API has no authentication and the load balancer serves plain HTTP. Those are the first two things I'd fix. After that, passwords live in Terraform state and Kubernetes Secrets, and there are no network policies."

### Cost

**What does it cost and what drives it?**
> "About forty-nine cents an hour by my estimate from list prices. I haven't reconciled that against a bill yet. The nodes and the EKS control plane are most of it, then the NAT gateway. The database is one of the cheapest parts."

**How do you stop it running away?**
> "A script checks remaining credits and blocks the deploy below a reserve. After teardown another script scans the whole region for anything still billing. That scan found an unrelated test resource before this project had created anything."

---

## Hard questions

### "Did you build this yourself?" / "Did you use AI?"

Answer truthfully. A prepared, honest answer is stronger than a vague one, and the follow-up questions will reveal the truth anyway.

If AI tooling did much of the writing, an honest version is:

> "I used an AI coding assistant heavily for this. It wrote most of the first drafts of the Terraform, the chart and the scripts. What I did was set the constraints and make the decisions, like moving to managed OpenSearch and working within the Free plan's limits, run it against my real AWS account, and work through what broke. I then went through every file until I could explain it, which is why I can walk you through the IRSA trust policy or the 502 in detail. I think directing those tools well and verifying what they produce is part of the job now, and I'd rather be upfront about it."

Then prove it by explaining something deep without notes. Adjust the wording to match what you actually did. Do not say you wrote it all by hand if you did not.

### "What was the hardest part?"

> "The failures that only showed up on the second run or under traffic. The first deploy problem had a clear error. The certificate problem only appeared when I reran the script, and the 502 only appeared when I tested under load. Both taught me that passing once isn't evidence."

### "This is a toy. How is it relevant?"

> "The application is deliberately small. The mechanisms aren't: IRSA, migration hooks, private networking, IAM-signed log shipping, idempotent automation and failure testing are the same at any scale. What's missing for production I can list: multi-AZ data stores, HTTPS, authentication, metrics, a pipeline. I'd rather show a small thing I understand end to end."

### "What would you do differently?"

> "Write the failure tests earlier. I found the 502 at the end; if I'd tested pod deletion as soon as the app was serving, I'd have designed graceful shutdown in from the start. I'd also have run the deploy script twice before calling it done."

### "You estimated cost but didn't verify it?"

> "Correct. The hourly figure is from list prices and I've said so in the docs. The credit balance from the billing API is real. Reconciling the estimate against actual billing data after a few sessions is on my list."

### "What haven't you tested?"

Know this list. Volunteering it shows honesty.

> "The teardown script hasn't had a full run yet. The rollback and node-drain procedures are documented but not exercised. The 502 fix is designed, not applied. And I have no client-side latency numbers from the load test, only CPU and replica counts."

Update this answer as you complete each item.

### "How would you scale this to a thousand requests per second?"

> "First measure where it breaks. From the load test, pods saturate before anything else, so raise the replica ceiling and let nodes scale with Karpenter. Then the database: four pods hold twenty connections, so more pods need a pooler like RDS Proxy, and a bigger instance or read replicas. I'd add caching for the list endpoint, pagination so responses stay small, and metrics so I'm tuning from data."

### "A deploy just failed in production. What do you do?"

> "Check impact first: are users affected? With this design the migration hook fails before new pods start, so old pods keep serving. Then find the layer from the deploy log, read the failing component's own logs, and decide between rolling back and fixing forward. Roll back if users are affected. Afterwards, write it up: what happened, why, how we'd detect it sooner."

---

## Questions to ask them

Asking good questions shows you think like an SRE.

- "What are your SLOs, and what happens when an error budget is spent?"
- "How does a change get from a pull request to production here?"
- "What does on-call look like, and what was a recent incident you learned from?"
- "How do pods get cloud credentials in your clusters?"
- "What's the piece of toil the team most wants to automate?"

---

## Whiteboard version

If asked to draw it, draw in this order and talk as you go:

1. A big box: **AWS, ap-south-1**. Inside it, a box: **VPC 10.20.0.0/16**.
2. Split the VPC into a thin top band, **public subnets**, and a large lower area, **private subnets**.
3. Public band: **ALB** and **NAT gateway**.
4. Private area: a box for **EKS**. Inside: **API pods (2 to 4)**, **Fluent Bit**, **LB controller**.
5. To the right of EKS: **RDS PostgreSQL** and **OpenSearch**.
6. Below EKS: **Ops host (no public IP)**.
7. Outside the VPC: **ECR**, **S3 (state)**, **IAM**, **SSM**.
8. Arrows: user → ALB → pods → RDS. Fluent Bit → OpenSearch. Pods → NAT → internet. SSM → ops host.
9. On the left, outside AWS: **laptop: Terraform, Docker, Helm, Ansible**.

Compare your drawing with `00-architecture.png` until they match.

---

## Numbers to know

Every one of these is from the real build.

| Fact | Value |
|------|-------|
| AWS resources in Terraform | 50 (48 platform + 2 bootstrap) |
| Region and AZs | ap-south-1, two AZs |
| VPC range | 10.20.0.0/16 |
| Kubernetes version | 1.37 |
| Nodes | 2 × m7i-flex.large (2 vCPU, 8 GiB each) |
| Database | PostgreSQL 18.3, db.t4g.micro, single-AZ |
| Log store | OpenSearch 2.19, t3.small.search, one node |
| Ops host | t3.small, Amazon Linux 2023 |
| API pods | 2 minimum, 4 maximum, target 70% CPU |
| Pod resources | 100m CPU and 128Mi requested, 256Mi memory limit |
| Deploy time from nothing | About 30 minutes |
| Redeploy time | About 4 minutes |
| Runs before a clean deploy | 4 |
| Issues documented | 14 |
| Load test | CPU peaked at 649% of request; 2 → 4 replicas |
| Pod-kill test | One 502 in 12 requests; replacement in about 20 seconds |
| Ansible first run | ok=14, changed=10, failed=0 |
| Ansible second run | ok=11, changed=0, skipped=2 |
| Log records in the screenshot | 214,846 (mostly from load tests) |
| Log retention | 3 days |
| Estimated cost | About $0.49/hour, about $12/day (from list prices, not a bill) |
| EKS control plane | $0.10/hour; $0.60 in extended support |
| vCPU quota | 8 allowed; design uses 6 |

## Screenshot index for the interview

| When you say | Show |
|--------------|------|
| "Here's the architecture" | `00-architecture.png` |
| "One command" | `12-up-finished.png` |
| "The cluster" | `01-cluster.png` |
| "Releases and workloads" | `02-workloads.png` |
| "Infrastructure as code, no drift" | `03-terraform.png` |
| "The API" | `04-api.png`, `20-api-docs.png` |
| "The ops host has no way in" | `05-opshost-security.png` |
| "Cost guardrails" | `06-automation.png` |
| "Managing the host without SSH" | `07-opshost-ssm.png` |
| "Autoscaling" | `08-hpa.png` |
| "The 502" | `09-pod-kill.png` |
| "Idempotent configuration" | `10-ansible.png` |
| "How I debugged the first failure" | `11-debug-migration.png` |
| "The schema" | `13-database-schema.png` |
| "Data and connection pools" | `14-database-data.png` |
| "Database security" | `15-database-rds.png` |
| "Structured logs" | `21-dashboards-app-logs.png` |
| "Searching for errors" | `22-dashboards-errors.png` |

## Where to go deeper

| Topic | Read |
|-------|------|
| Any concept above | [learning guide](learning/00-README.md) |
| Decisions and trade-offs | [ARCHITECTURE.md](../ARCHITECTURE.md) |
| All fourteen issues | [TROUBLESHOOTING.md](TROUBLESHOOTING.md) |
| Commands for a live demo | [TESTING.md](TESTING.md) |
