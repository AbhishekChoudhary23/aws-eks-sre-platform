# Chapter 1: The big picture

## Why this chapter exists

Before learning eight tools, you need a map. This chapter explains what job each tool does, so that later chapters feel like filling in a picture you already know.

## What is SRE?

Site Reliability Engineering is the job of keeping software running well for its users. A developer asks "does my code work?". An SRE asks "will it keep working at 3 a.m. under ten times the traffic, and how will we know if it does not?".

SRE work falls into a few buckets. This project touches each one:

| Bucket | Question it answers | Where this project does it |
|--------|---------------------|----------------------------|
| Provisioning | How do servers and networks get created? | Terraform |
| Configuration | How does software get installed on a server? | Ansible |
| Packaging | How does code become something runnable anywhere? | Docker |
| Orchestration | Who starts, stops and heals the running copies? | Kubernetes on EKS |
| Release | How does a new version get out safely? | Helm, with a migration hook |
| Data | Where does state live and how does its shape change? | RDS PostgreSQL and Alembic |
| Observability | How do we see what the system is doing? | Fluent Bit, OpenSearch, Dashboards |
| Automation | How do we stop doing things by hand? | Bash and Python scripts |
| Reliability | Does it survive load and failure? | HPA test, pod-kill test |
| Cost and security | Is it safe and affordable? | Private subnets, IAM roles, credit guard |

A word you will meet often is **toil**: manual, repetitive work that a script could do. A large part of SRE is removing toil. `scripts/up.sh` exists because creating this platform by hand takes about forty steps.

## What is Incident Desk?

It is a small web service for tracking incidents (outages). You can create an incident, list incidents, and change an incident's status. The application is deliberately simple. The point of the project is everything around it.

An incident has these fields:

| Field | Example |
|-------|---------|
| `id` | `4` |
| `title` | `Payment webhook failures` |
| `severity` | `sev1` (most serious) to `sev4` |
| `status` | `open`, `mitigated`, or `resolved` |
| `description` | free text |
| `created_at` | timestamp |

## The architecture

![Architecture](../screenshots/00-architecture.png)

Read the diagram in three layers.

**Layer 1, your laptop (left).** You run one script. It calls Terraform, Docker, Helm and Ansible in the right order.

**Layer 2, the network (purple box).** A private network in AWS, split into public subnets (reachable from the internet) and private subnets (not reachable). Only the load balancer and the NAT gateway sit in the public part. Everything that holds code or data is private.

**Layer 3, the workloads (inside the private subnets).** The Kubernetes cluster runs the application and the log shipper. Next to it are the database, the search cluster for logs, and one plain server called the ops host.

## How a request travels

Follow one `POST /api/incidents` from a user's laptop to the database:

1. The user's computer looks up the load balancer's DNS name and sends an HTTP request.
2. The request enters the VPC through the **internet gateway** and reaches the **Application Load Balancer** in a public subnet.
3. The load balancer picks a healthy pod and forwards the request straight to that pod's IP address in a private subnet.
4. Inside the pod, **uvicorn** (the web server) hands the request to **FastAPI**. FastAPI checks that the JSON has a valid title and severity.
5. The code opens a database session and sends an `INSERT` to **RDS PostgreSQL** over an encrypted connection.
6. PostgreSQL stores the row and returns the new `id`.
7. FastAPI returns `201 Created` with the incident as JSON. The response travels back the same way.
8. On the way out, the application writes one JSON line to standard output describing the request.

## How a log line travels

That JSON line from step 8 has its own journey:

1. The container runtime writes the line to a file on the node, under `/var/log/containers/`.
2. **Fluent Bit**, which runs on every node, is watching those files. It reads the new line.
3. Fluent Bit asks the Kubernetes API which pod wrote it and attaches the pod name and namespace.
4. Fluent Bit signs an HTTPS request with its AWS identity and sends the line to **OpenSearch**.
5. OpenSearch stores it in an index named for the day, such as `logs-2026.11.16`.
6. You open **OpenSearch Dashboards** and search for it.

![Logs in Dashboards](../screenshots/21-dashboards-app-logs.png)

## How a deploy travels

When you run `scripts/up.sh`:

1. **Preflight.** The script checks the tools exist, that you are in the right AWS account, that the vCPU quota is enough, and that credits remain.
2. **Terraform bootstrap.** Creates the image repository (ECR).
3. **Docker.** Builds the application image and pushes it to ECR with a timestamp tag.
4. **Terraform platform.** Creates the network, cluster, database, search domain and ops host. This is the slow part.
5. **Helm.** Installs the load balancer controller, then the application (which first runs the database migration), then Fluent Bit.
6. **Ansible.** Configures the ops host.
7. **Smoke test.** Calls `/healthz` through the load balancer.

![up.sh finishing](../screenshots/12-up-finished.png)

## Why these tools and not others

You will be asked this. Short answers, with the longer reasoning in [ARCHITECTURE.md](../../ARCHITECTURE.md):

| Choice | Reason |
|--------|--------|
| Kubernetes instead of plain servers | Self-healing, autoscaling and rolling updates come built in |
| EKS instead of installing Kubernetes yourself | AWS runs the control plane; you only manage worker nodes |
| Terraform instead of clicking in the console | Repeatable, reviewable, and destroyable with one command |
| Helm instead of raw YAML | One chart serves many environments, and hooks order the migration |
| RDS instead of a database pod | Managed backups, patching and network isolation |
| Fluent Bit instead of Logstash | About 50 MB of memory per node instead of a 1 GB Java process |
| Ansible for the ops host | A plain server still needs software installed in a repeatable way |
| Tear down after each session | The AWS credits are limited, and it forces the automation to be reliable |

## Declarative and imperative

One idea runs through most of these tools, so learn it now.

- **Imperative** means you give steps: "create a server, then install Docker, then start the app".
- **Declarative** means you describe the result: "there should be two copies of this app running". The tool works out the steps and keeps checking that reality matches.

Terraform, Kubernetes, Helm and Ansible are all mostly declarative. The scripts in `scripts/` are imperative glue that calls the declarative tools in order.

The benefit of declarative tools is that running them twice is safe. If the two copies already exist, nothing happens. That property is called **idempotency**, and Chapter 13 shows what happened when one step of this project turned out not to have it.

## Beyond this project

- **The three pillars of observability.** Logs (what happened), metrics (how much, how fast) and traces (where time went across services). This project has logs only. Metrics would come from Prometheus; traces from OpenTelemetry.
- **Platform engineering.** Building internal tools so developers can deploy without knowing all of this. `up.sh` is a tiny version of that idea.
- **GitOps.** Storing the desired state in Git and letting a tool such as Argo CD apply it. Here, deploys run from a laptop.
- **The Twelve-Factor App.** Twelve rules for apps that run well in containers: config from environment variables, logs to stdout, stateless processes. Incident Desk follows several; Chapter 3 points them out.

## Check yourself

1. Name the tool responsible for each: creating the VPC, installing Docker on the ops host, restarting a crashed application copy, changing the database schema.
2. Which two things sit in the public subnets, and why only those?
3. Trace a request from the browser to the database in six steps.
4. What is the difference between declarative and imperative? Give one example of each from this project.
5. What does "toil" mean, and which file in this project removes the most of it?

## References

- Google, *Site Reliability Engineering* (free online): https://sre.google/sre-book/table-of-contents/
- Google, *The Site Reliability Workbook* (free online): https://sre.google/workbook/table-of-contents/
- The Twelve-Factor App: https://12factor.net/
- DevOps roadmap, a visual list of what to learn: https://roadmap.sh/devops
- AWS Well-Architected Framework: https://aws.amazon.com/architecture/well-architected/
- OpenTelemetry observability primer: https://opentelemetry.io/docs/concepts/observability-primer/
