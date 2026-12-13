# Chapter 15: References and study plan

Every resource from the earlier chapters in one place, followed by a plan for working through them. All links were checked on 2026-11-16.

## How to study

- **Do, then read.** Run the project's command first, see the output, then read the documentation for what you just saw.
- **Official documentation first.** It is current and correct. Blog posts go stale.
- **One tool at a time.** Finish its chapter and exercise before starting the next.
- **Explain it aloud.** If you cannot explain a concept without notes, you do not know it yet.
- **Break it.** Change one value, predict the result, then check.

## Four-week plan

Roughly one hour a day. Bring the platform up only on the days marked.

### Week 1: foundations

| Day | Chapter | Do |
|-----|---------|-----|
| 1 | [1 Big picture](01-big-picture.md) | Draw the architecture from memory |
| 2 | [2 AWS networking](02-aws-networking.md) | Work out the address count of three CIDR ranges by hand |
| 3 | [3 Python app](03-python-application.md) | Run the tests; add one test of your own |
| 4 | [4 Docker](04-docker.md) | Build the image; read `docker history` |
| 5 | [4 Docker](04-docker.md) | Run `docker compose up` and call the API locally |
| 6 | [5 Terraform](05-terraform.md) | Read every `.tf` file; run `terraform validate` |
| 7 | Review | Answer all "Check yourself" questions for chapters 1 to 5 |

### Week 2: Kubernetes

| Day | Chapter | Do |
|-----|---------|-----|
| 8 | [6 Kubernetes](06-kubernetes.md) | Read only. Do the kubernetes.io interactive tutorial |
| 9 | [6 Kubernetes](06-kubernetes.md) | **Platform up.** Every command in "See it yourself" |
| 10 | [7 EKS](07-eks.md) | **Platform up.** Trace IRSA: annotation, env vars, IAM role |
| 11 | [8 Helm](08-helm.md) | `helm template` the chart and read all the output |
| 12 | [8 Helm](08-helm.md) | **Platform up.** Deploy, view history, roll back |
| 13 | [5 Terraform](05-terraform.md) | **Platform up.** `state list`, `state show`, a no-apply `plan` experiment |
| 14 | Review | Questions for chapters 6 to 8 |

### Week 3: data, logs, configuration

| Day | Chapter | Do |
|-----|---------|-----|
| 15 | [9 Database](09-database.md) | Read. Write five SQL queries on paper |
| 16 | [9 Database](09-database.md) | **Platform up.** psql pod; the add-a-column exercise |
| 17 | [10 Logging](10-logging.md) | Read. Follow one log line through the config files |
| 18 | [10 Logging](10-logging.md) | **Platform up.** Dashboards; build one chart |
| 19 | [11 Ansible](11-ansible.md) | Read the playbook line by line |
| 20 | [11 Ansible](11-ansible.md) | **Platform up.** Add a task; run twice; confirm `changed=0` |
| 21 | Review | Questions for chapters 9 to 11 |

### Week 4: operating it

| Day | Chapter | Do |
|-----|---------|-----|
| 22 | [12 Automation](12-automation.md) | Read `up.sh` and `down.sh` top to bottom |
| 23 | [13 Reliability](13-reliability.md) | **Platform up.** Run both failure tests yourself |
| 24 | [13 Reliability](13-reliability.md) | **Platform up.** Apply the `preStop` fix; rerun the pod-kill test |
| 25 | [14 Security and cost](14-security-and-cost.md) | Pick one gap from the table and plan its fix |
| 26 | [TROUBLESHOOTING.md](../TROUBLESHOOTING.md) | Retell each issue from memory |
| 27 | [INTERVIEW.md](../INTERVIEW.md) | Say the two-minute pitch aloud, three times |
| 28 | Everything | Full walkthrough aloud with the screenshots open |

Eight platform sessions of about two hours cost roughly $8 in credits.

## Next projects, in order of value

1. **Fix the 502.** `preStop`, grace period, readiness gates. Rerun the test. The best interview story available.
2. **HTTPS.** ACM certificate, HTTPS listener, redirect from HTTP.
3. **CI/CD.** GitHub Actions: test, build, push, deploy, with OIDC to AWS.
4. **Metrics.** Prometheus and Grafana, or a `/metrics` endpoint and one alert.
5. **NetworkPolicy.** Default-deny in `app`, allow only DNS and the database.
6. **Secrets.** Secrets Manager with External Secrets Operator.
7. **Index template.** Zero replicas and explicit mappings for `logs-*`.
8. **A second migration.** The add-a-column exercise, done with expand-then-contract.

## Reference library

### SRE and general

| Resource | Why |
|----------|-----|
| [Google SRE book](https://sre.google/sre-book/table-of-contents/) | The founding text. Free. Read the chapters on SLOs, monitoring, toil and postmortems |
| [SRE Workbook](https://sre.google/workbook/table-of-contents/) | Practical follow-up with worked examples |
| [The Twelve-Factor App](https://12factor.net/) | Short. How to write apps that run well in containers |
| [DevOps roadmap](https://roadmap.sh/devops) | A visual map of the whole field |
| [AWS Well-Architected Framework](https://aws.amazon.com/architecture/well-architected/) | AWS's own design principles, in six pillars |
| [Principles of Chaos Engineering](https://principlesofchaos.org/) | One page |

### AWS

| Resource | Why |
|----------|-----|
| [AWS Skill Builder](https://skillbuilder.aws/) | Free official courses. Start with Cloud Practitioner Essentials |
| [Amazon VPC user guide](https://docs.aws.amazon.com/vpc/latest/userguide/what-is-amazon-vpc.html) | Networking reference |
| [NAT gateways](https://docs.aws.amazon.com/vpc/latest/userguide/vpc-nat-gateway.html) | |
| [Security groups](https://docs.aws.amazon.com/vpc/latest/userguide/vpc-security-groups.html) | |
| [IAM introduction](https://docs.aws.amazon.com/IAM/latest/UserGuide/introduction.html) | Users, roles, policies |
| [IAM best practices](https://docs.aws.amazon.com/IAM/latest/UserGuide/best-practices.html) | |
| [Signature Version 4](https://docs.aws.amazon.com/general/latest/gr/signature-version-4.html) | How requests are signed |
| [Application Load Balancer](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/introduction.html) | Listeners, target groups, health checks |
| [Systems Manager Session Manager](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager.html) | Access without SSH |
| [Free plan rules](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html) | What the account can and cannot do |
| [AWS Budgets](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html) | Spending alerts |
| [AWS Pricing Calculator](https://calculator.aws/) | Check the cost estimates in this guide |

### Python

| Resource | Why |
|----------|-----|
| [FastAPI tutorial](https://fastapi.tiangolo.com/tutorial/) | Excellent and step by step |
| [Pydantic](https://docs.pydantic.dev/latest/) | Validation |
| [SQLAlchemy 2.0 tutorial](https://docs.sqlalchemy.org/en/20/tutorial/) | The ORM |
| [SQLAlchemy pooling](https://docs.sqlalchemy.org/en/20/core/pooling.html) | Connection pools |
| [pytest](https://docs.pytest.org/en/stable/getting-started.html) | Testing |
| [Python logging how-to](https://docs.python.org/3/howto/logging.html) | |
| [boto3 quickstart](https://boto3.amazonaws.com/v1/documentation/api/latest/guide/quickstart.html) | AWS from Python |

### Docker

| Resource | Why |
|----------|-----|
| [Docker get started](https://docs.docker.com/get-started/) | The official introduction |
| [Multi-stage builds](https://docs.docker.com/build/building/multi-stage/) | |
| [Dockerfile best practices](https://docs.docker.com/build/building/best-practices/) | |
| [Docker Compose](https://docs.docker.com/compose/) | |
| [Amazon ECR](https://docs.aws.amazon.com/AmazonECR/latest/userguide/what-is-ecr.html) | |

### Terraform

| Resource | Why |
|----------|-----|
| [AWS get-started tutorials](https://developer.hashicorp.com/terraform/tutorials/aws-get-started) | Hands-on from zero |
| [Language reference](https://developer.hashicorp.com/terraform/language) | |
| [State](https://developer.hashicorp.com/terraform/language/state) | The most important concept |
| [S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3) | |
| [Modules](https://developer.hashicorp.com/terraform/language/modules) | |
| [AWS provider docs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs) | Keep this open while reading the `.tf` files |

### Kubernetes

| Resource | Why |
|----------|-----|
| [Kubernetes basics tutorial](https://kubernetes.io/docs/tutorials/kubernetes-basics/) | Interactive, in the browser |
| [Concepts](https://kubernetes.io/docs/concepts/) | The reference for every object |
| [Deployments](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/) | |
| [Services](https://kubernetes.io/docs/concepts/services-networking/service/) | |
| [Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/) | |
| [Probes](https://kubernetes.io/docs/concepts/configuration/liveness-readiness-startup-probes/) | |
| [Pod lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/) | Termination; needed for the 502 fix |
| [Horizontal Pod Autoscaling](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/) | |
| [PodDisruptionBudgets](https://kubernetes.io/docs/tasks/run-application/configure-pdb/) | |
| [Network policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/) | |
| [Security](https://kubernetes.io/docs/concepts/security/) | |
| [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/) | |
| [kubectl quick reference](https://kubernetes.io/docs/reference/kubectl/quick-reference/) | Print it |
| [Debugging applications](https://kubernetes.io/docs/tasks/debug/debug-application/) | |
| [Graceful shutdown (Learnk8s)](https://learnk8s.io/graceful-shutdown) | The clearest explanation of the 502 race |

### Amazon EKS

| Resource | Why |
|----------|-----|
| [EKS user guide](https://docs.aws.amazon.com/eks/latest/userguide/what-is-eks.html) | |
| [EKS Workshop](https://www.eksworkshop.com/) | Free, hands-on, maintained by AWS |
| [EKS best practices guide](https://docs.aws.amazon.com/eks/latest/best-practices/introduction.html) | Security, reliability, cost, networking |
| [IAM roles for service accounts](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html) | IRSA |
| [EKS Pod Identity](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html) | The newer alternative |
| [Access entries](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html) | |
| [Version lifecycle](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html) | Standard and extended support |
| [AWS Load Balancer Controller](https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/) | Every Ingress annotation |
| [Karpenter](https://karpenter.sh/docs/) | Node autoscaling |

### Helm and GitOps

| Resource | Why |
|----------|-----|
| [Using Helm](https://helm.sh/docs/intro/using_helm/) | |
| [Chart template guide](https://helm.sh/docs/chart_template_guide/) | Work through it with this project's chart open |
| [Chart hooks](https://helm.sh/docs/topics/charts_hooks/) | |
| [Chart best practices](https://helm.sh/docs/chart_best_practices/) | |
| [Argo CD](https://argo-cd.readthedocs.io/en/stable/) | GitOps |

### Database

| Resource | Why |
|----------|-----|
| [PostgreSQL tutorial](https://www.postgresql.org/docs/current/tutorial.html) | SQL from the start |
| [psql reference](https://www.postgresql.org/docs/current/app-psql.html) | Every backslash command |
| [Alembic tutorial](https://alembic.sqlalchemy.org/en/latest/tutorial.html) | Migrations |
| [Amazon RDS user guide](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Welcome.html) | |
| [RDS best practices](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/CHAP_BestPractices.html) | |
| [AWS Secrets Manager](https://docs.aws.amazon.com/secretsmanager/latest/userguide/intro.html) | |
| [External Secrets Operator](https://external-secrets.io/latest/) | |

### Logging and observability

| Resource | Why |
|----------|-----|
| [Fluent Bit manual](https://docs.fluentbit.io/manual) | |
| [Fluent Bit OpenSearch output](https://docs.fluentbit.io/manual/pipeline/outputs/opensearch) | Every setting in the values file |
| [OpenSearch documentation](https://docs.opensearch.org/latest/) | |
| [Index State Management](https://docs.opensearch.org/latest/im-plugin/ism/index/) | Retention |
| [OpenSearch access control](https://docs.opensearch.org/latest/security/access-control/index/) | Roles and mappings |
| [Dashboards Query Language](https://docs.opensearch.org/latest/dashboards/dql/) | |
| [Amazon OpenSearch Service guide](https://docs.aws.amazon.com/opensearch-service/latest/developerguide/what-is.html) | |
| [Fine-grained access control](https://docs.aws.amazon.com/opensearch-service/latest/developerguide/fgac.html) | |
| [OpenTelemetry primer](https://opentelemetry.io/docs/concepts/observability-primer/) | Logs, metrics, traces |
| [Prometheus overview](https://prometheus.io/docs/introduction/overview/) | Metrics |
| [Grafana Loki](https://grafana.com/docs/loki/latest/) | A cheaper log store |

### Ansible

| Resource | Why |
|----------|-----|
| [Getting started](https://docs.ansible.com/ansible/latest/getting_started/index.html) | |
| [Playbook guide](https://docs.ansible.com/ansible/latest/playbook_guide/index.html) | Loops, conditionals, handlers, roles |
| [`aws_ec2` inventory](https://docs.ansible.com/ansible/latest/collections/amazon/aws/aws_ec2_inventory.html) | |
| [`aws_ssm` connection](https://docs.ansible.com/ansible/latest/collections/amazon/aws/aws_ssm_connection.html) | |
| [Ansible Vault](https://docs.ansible.com/ansible/latest/vault_guide/index.html) | Secrets |

### Scripting and CI/CD

| Resource | Why |
|----------|-----|
| [Bash reference manual](https://www.gnu.org/software/bash/manual/bash.html) | |
| [ShellCheck](https://www.shellcheck.net/) | Paste a script and see its bugs |
| [GitHub Actions](https://docs.github.com/en/actions) | |
| [OIDC for GitHub Actions](https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect) | Deploy to AWS with no stored keys |

## Certifications that match this material

| Certification | Covers | Matching chapters |
|---------------|--------|-------------------|
| AWS Certified Cloud Practitioner | AWS basics, billing | 2, 14 |
| AWS Certified Solutions Architect Associate | VPC, IAM, RDS, load balancing, design | 2, 7, 9, 14 |
| HashiCorp Terraform Associate | State, workflow, modules | 5 |
| Certified Kubernetes Application Developer (CKAD) | Pods, Deployments, probes, Jobs, Services | 6, 8 |
| Certified Kubernetes Administrator (CKA) | Cluster operations, networking, troubleshooting | 6, 7, 13 |
| AWS Certified DevOps Engineer Professional | CI/CD, monitoring, automation | 10, 12, 13 |

Certifications help get interviews. Being able to explain what you built, and what broke, is what passes them.

## This project's own documents

| Document | Use it for |
|----------|-----------|
| [ARCHITECTURE.md](../../ARCHITECTURE.md) | Decisions, trade-offs, known limitations |
| [TESTING.md](../TESTING.md) | Every command to exercise the platform |
| [TROUBLESHOOTING.md](../TROUBLESHOOTING.md) | Fourteen problems and how each was debugged |
| [INTERVIEW.md](../INTERVIEW.md) | How to present the project |
| [screenshots/README.md](../screenshots/README.md) | What each screenshot shows and how it was made |
