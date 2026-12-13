# LinkedIn post: Incident Desk

Every number below comes from the actual build on 2026-11-16. Replace `<repo link>` before posting. LinkedIn's limit is 3,000 characters; the main post is about 2,600.

## Main post

```
I built a production-style SRE platform on AWS with one rule: one command to create it, one command to destroy it.

It took four runs before that first command finished cleanly. Those failures taught me more than the build did.

𝗪𝗵𝗮𝘁 𝗶𝘁 𝗶𝘀
"Incident Desk" is an incident-tracking API (Python, FastAPI, PostgreSQL) running on Amazon EKS, with centralized logging and a hardened ops host. 50 AWS resources, all defined in Terraform.

𝗧𝗵𝗲 𝘀𝘁𝗮𝗰𝗸, 𝗮𝗻𝗱 𝘄𝗵𝗮𝘁 𝗲𝗮𝗰𝗵 𝘁𝗼𝗼𝗹 𝗱𝗼𝗲𝘀
🔹 Terraform: VPC, EKS 1.37, RDS, OpenSearch, IAM roles for service accounts
🔹 Docker: multi-stage non-root image, plus a containerized Ansible control node
🔹 Kubernetes: HPA, PodDisruptionBudget, topology spread, restricted security contexts
🔹 Helm: my own chart, with the DB migration as a pre-upgrade hook
🔹 Ansible: configures a private EC2 ops host over AWS SSM. No SSH key, no public IP, zero inbound rules
🔹 PostgreSQL on RDS: private subnets, schema managed by Alembic
🔹 Fluent Bit → Amazon OpenSearch: structured JSON logs, IAM-signed (SigV4), least-privilege write role, 3-day retention policy
🔹 Python automations: a credit guard that blocks deploys when budget runs low, and a scanner that lists anything still billing after teardown

𝗪𝗵𝗮𝘁 𝗯𝗿𝗼𝗸𝗲
1️⃣ The migration Job failed with "No module named 'app'". Unit tests passed, but the alembic CLI resolves imports differently from pytest. Lesson: test the exact command the container runs, inside the container.

2️⃣ Re-running my "idempotent" script broke the cluster. Upgrading the AWS Load Balancer Controller chart issued a new webhook certificate, and every Service creation failed with an x509 error. Lesson: a script is not idempotent until you have run it twice.

3️⃣ OpenSearch silently rejected log lines. One field, "status", was a number in request logs and text in business logs. Lesson: log field names are a contract, exactly like an API.

4️⃣ I killed a pod under traffic: 1 of 10 requests returned 502. The replacement pod came up in seconds, but the ALB had not deregistered the old one. Self-healing is not the same as zero failed requests. That fix is next on my list.

𝗪𝗵𝗮𝘁 𝘄𝗼𝗿𝗸𝗲𝗱
✅ Under load, the HPA scaled from 2 to 4 pods in under 60 seconds
✅ The whole platform runs for about $0.49 an hour and is built to be torn down after every session, because it lives on AWS Free-plan credits
✅ A region-wide billing scan found a forgotten test resource before it drained my credits

𝗡𝗲𝘅𝘁
Graceful pod shutdown, NetworkPolicies, HTTPS, and a GitHub Actions pipeline with OIDC.

I wrote up every issue with the symptom, how I debugged it, and the fix. Repo and docs: <repo link>

What is the failure that taught you the most?

#SRE #DevOps #Kubernetes #AWS #EKS #Terraform #Ansible #Helm #Docker #Python #OpenSearch #Observability #PlatformEngineering
```

Notes on the wording:

- "50 AWS resources" is 48 in the platform stack plus 2 in the bootstrap stack.
- The $0.49 an hour figure is an estimate from list prices, not a billed amount. Say "about".
- The bold headings use Unicode bold characters because LinkedIn has no formatting. If they look wrong on your phone, replace them with plain capitals.
- Put the repo link in the first comment as well. Posts with outside links in the body sometimes get less reach.
- If AI tooling helped you build this, consider saying so in a line. Interviewers will ask how you built it, and being upfront is the stronger position.

## Short version (about 900 characters)

```
One command to build it. One command to destroy it.

I built "Incident Desk": a FastAPI + PostgreSQL service on Amazon EKS with Fluent Bit → OpenSearch logging and an Ansible-managed ops host reachable only through SSM. 50 AWS resources in Terraform, deployed with my own Helm chart.

It took four runs to get a clean deploy. The best lessons:
• Unit tests passed, the migration Job still failed. Test the exact container command.
• My "idempotent" script broke on the second run. Run it twice before calling it that.
• A log field with two data types made OpenSearch drop records. Field names are a contract.
• Killing a pod under traffic cost one 502 in ten requests. Self-healing is not zero downtime.

HPA scaled 2 → 4 pods in under 60 seconds. Runs at about $0.49/hour and tears down to zero.

Write-up of every issue and fix: <repo link>

#SRE #DevOps #Kubernetes #AWS #Terraform
```

## Screenshots

All of these are already in `docs/screenshots/`. See `docs/screenshots/README.md` for how each was made.

LinkedIn shows up to 20 images; 6 to 8 is the useful range. The first image is the one people see in the feed.

| Order | File | Why it matters |
|-------|------|----------------|
| 1 | `00-architecture.png` | Cover image. Readers decide in one second whether to stop scrolling |
| 2 | `12-up-finished.png` | Proves the one-command claim |
| 3 | `01-cluster.png` | Real EKS cluster, everything `Running` |
| 4 | `21-dashboards-app-logs.png` | The strongest observability image: 214,846 parsed log records |
| 5 | `08-hpa.png` | You tested behaviour, not just deployed: 2 to 4 replicas |
| 6 | `09-pod-kill.png` | The `502`. Honest failure analysis stands out |
| 7 | `11-debug-migration.png` | Supports the "what broke" story |
| 8 | `10-ansible.png` | Idempotent rerun, `changed=0` |

Others available: `14-database-data` (rows in RDS plus connection pools), `13-database-schema`, `15-database-rds`, `02-workloads`, `03-terraform`, `04-api`, `05-opshost-security`, `06-automation`, `07-opshost-ssm`, `20-api-docs`, `22-dashboards-errors`.

The terminal images are real command output rendered in a terminal-style frame, not photographs of your terminal window. If you prefer window captures, rerun the commands from `docs/TESTING.md` and screenshot them yourself.

Not included: AWS Console pages. Take those by hand if you want them.

## Before you post: redact

- **AWS account ID** `<account-id>`. It appears in ARNs, the ECR URL, the kubectl context name, and the OpenSearch cluster name.
- **Passwords.** Never screenshot `terraform output -raw ...password` or a decoded Kubernetes Secret.
- **OpenSearch endpoint and RDS hostname.** Low risk because they are private, but blur them.
- **ALB hostname.** The API is public and unauthenticated. Blur it, or post after `scripts/down.sh` has run.
- **Your IAM user name** in `aws sts get-caller-identity` output.
- **Email address** in browser profile icons and console headers.

The files in `docs/screenshots/` already have the account ID, IAM user name, ALB hostname, OpenSearch endpoint and Elastic IPs masked. The list above applies to any extra screenshots you take by hand.

## Posting tips

- Use a dark terminal theme with a large font (16pt or more). Small text is unreadable on mobile.
- Crop each image to the relevant lines. One point per screenshot.
- Post on a weekday morning in your target time zone.
- Reply to every comment in the first hour.
- Pin the repository on your GitHub profile and make sure the README links to `ARCHITECTURE.md`, `docs/TESTING.md` and `docs/TROUBLESHOOTING.md` before the post goes out. The repository does not have a README or a git history yet.
