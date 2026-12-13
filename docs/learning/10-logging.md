# Chapter 10: Logging and observability

## Why it exists

With one server, you log in and read a log file. With pods spread over several nodes, appearing and disappearing, that stops working. The pod that logged the error may already be gone, and its log with it.

**Centralised logging** ships every log line to one searchable place the moment it is written. This project uses the pattern often called **EFK**: a search engine (originally Elasticsearch), a shipper (Fluentd or Fluent Bit), and a web UI (Kibana). Here the search engine and UI are their open-source successors, **OpenSearch** and **OpenSearch Dashboards**, run as a managed AWS service.

## Core ideas

### The pipeline

```
app writes JSON to stdout
        │
container runtime writes it to /var/log/containers/<pod>.log on the node
        │
Fluent Bit (one per node) tails the files, adds pod metadata
        │  HTTPS, signed with AWS credentials
OpenSearch stores and indexes it
        │
OpenSearch Dashboards searches and charts it
```

### Fluent Bit

A small, fast log processor. Its configuration is a pipeline of stages:

| Stage | Job | Used here |
|-------|-----|-----------|
| Input | Where logs come from | `tail`: follow files |
| Parser | Turn text into fields | `docker`, `cri` formats |
| Filter | Change or enrich records | `kubernetes`: add pod name, namespace, labels |
| Output | Where logs go | `opensearch` |

Each record carries a **tag** (here `kube.*`). Filters and outputs use `Match` to choose which tags they handle.

It runs as a DaemonSet because log files live on each node's disk. It mounts the node's `/var/log` directory read-only.

### OpenSearch concepts

| Term | Meaning | Rough database equivalent |
|------|---------|---------------------------|
| Document | One JSON record. One log line | Row |
| Index | A collection of documents | Table |
| Field | A key in the document | Column |
| Mapping | The type of each field | Schema |
| Shard | A piece of an index; indexes are split for scale | Partition |
| Replica | A copy of a shard on another node | Standby copy |

Two behaviours cause most surprises:

**Dynamic mapping.** OpenSearch decides a field's type the first time it sees it. If `status` first arrives as `201`, the field becomes a number, permanently for that index. A later document with `"status": "resolved"` is rejected. This happened in this project.

**Daily indices.** Logs are written to one index per day (`logs-2026.11.16`). Deleting old logs is then cheap: drop a whole index instead of searching for old rows.

### Cluster health colours

| Colour | Meaning |
|--------|---------|
| Green | Every shard and every replica is placed |
| Yellow | All data is available, but some replicas have nowhere to go |
| Red | Some data is unavailable |

This domain is **yellow**, and that is expected. It has one node. A replica must live on a different node from its primary, and there is no other node. Nothing is lost; there is simply no redundancy.

### Index State Management

**ISM** is OpenSearch's lifecycle feature. A policy moves an index through states. The one here has two: `hot` (normal), then after 3 days, `delete`. It attaches automatically to any index matching `logs-*`.

Without retention, logs grow until the disk fills and the cluster stops accepting writes.

### Who may write: two layers of access

**Layer 1, network.** The domain is in private subnets. Its security group allows port 443 only from the cluster nodes and the ops host.

**Layer 2, identity.** **Fine-grained access control (FGAC)** is OpenSearch's own permission system:

- A **role** lists what is allowed: which indices, which actions.
- A **role mapping** says which users or which AWS IAM roles hold that role.

Fluent Bit signs each request with **SigV4**, AWS's request-signing method, using the IAM role it gets through IRSA (Chapter 7). OpenSearch verifies the signature, sees which IAM role signed it, looks up the mapping, and applies the role.

The chain end to end:

```
Kubernetes ServiceAccount logging/fluent-bit
   → (IRSA) IAM role incident-desk-eks-fluent-bit
   → (SigV4) signed request to OpenSearch
   → (role mapping) OpenSearch role log_writer
   → may write to logs-* and nothing else
```

No password is involved anywhere.

### DQL

**Dashboards Query Language** is what you type in the search bar:

| Query | Finds |
|-------|-------|
| `kubernetes.namespace_name:app` | Logs from the `app` namespace |
| `app.msg:"incident created"` | An exact phrase |
| `app.status >= 400` | Numeric comparison |
| `app.method:POST and app.status:201` | Both conditions |
| `app.path:/api/*` | Wildcard |
| `not app.path:"/docs"` | Negation |

Numeric comparisons work only because `app.status` is a number field. That is the pay-off of structured logging and consistent types.

## In this project

### The domain

[terraform/platform/opensearch.tf](../../terraform/platform/opensearch.tf):

```hcl
resource "aws_opensearch_domain" "logs" {
  domain_name    = "${var.project}-logs"
  engine_version = var.opensearch_version          # OpenSearch_2.19

  cluster_config {
    instance_type  = var.opensearch_instance_type  # t3.small.search
    instance_count = 1
  }

  ebs_options {
    ebs_enabled = true
    volume_type = "gp3"
    volume_size = var.opensearch_volume_gb         # 10
  }

  vpc_options {
    subnet_ids         = [aws_subnet.private[0].id]
    security_group_ids = [aws_security_group.opensearch.id]
  }

  encrypt_at_rest         { enabled = true }
  node_to_node_encryption { enabled = true }
  domain_endpoint_options {
    enforce_https       = true
    tls_security_policy = "Policy-Min-TLS-1-2-2019-07"
  }

  advanced_security_options {
    enabled                        = true
    internal_user_database_enabled = true
    master_user_options {
      master_user_name     = "admin"
      master_user_password = random_password.opensearch.result
    }
  }
}
```

FGAC (`advanced_security_options`) requires the three encryption settings above it. AWS refuses to enable it otherwise.

There are two kinds of identity: the `admin` user in OpenSearch's internal database (used by you in Dashboards and by the bootstrap Job), and IAM roles (used by Fluent Bit).

### Fluent Bit configuration

[helm/values/fluent-bit.yaml](../../helm/values/fluent-bit.yaml):

```
[INPUT]
    Name              tail
    Path              /var/log/containers/*.log
    Exclude_Path      /var/log/containers/fluent-bit-*.log
    multiline.parser  docker, cri
    Tag               kube.*
    Mem_Buf_Limit     10MB

[FILTER]
    Name                kubernetes
    Match               kube.*
    Merge_Log           On
    Merge_Log_Key       app
    Keep_Log            Off

[OUTPUT]
    Name                opensearch
    Match               kube.*
    Host                ${OS_HOST}
    Port                443
    TLS                 On
    AWS_Auth            On
    AWS_Region          ${AWS_REGION}
    Logstash_Format     On
    Logstash_Prefix     logs
    Suppress_Type_Name  On
    Replace_Dots        On
    Trace_Error         On
```

The settings that matter most:

| Setting | Effect |
|---------|--------|
| `Exclude_Path fluent-bit-*` | Fluent Bit does not ship its own logs. Otherwise an error would be logged, shipped, fail, be logged again, forever |
| `Mem_Buf_Limit 10MB` | Caps memory if OpenSearch is slow |
| `Merge_Log On` | If the log line is JSON, parse it into fields |
| `Merge_Log_Key app` | Put those fields under `app.`, giving `app.status`, `app.path` |
| `AWS_Auth On` | Sign requests with SigV4 |
| `Logstash_Format On` + `Logstash_Prefix logs` | Write to daily indices named `logs-YYYY.MM.DD` |
| `Replace_Dots On` | Kubernetes labels contain dots, which OpenSearch reads as nesting. Replace them with underscores |
| `Trace_Error On` | Print OpenSearch's full rejection message. This is what exposed the mapping bug |

`${OS_HOST}` is filled from an environment variable set by the deploy script, so the values file contains no environment-specific address.

### The bootstrap automation

[app/app/os_bootstrap.py](../../app/app/os_bootstrap.py) runs as a Helm post-upgrade hook and does three things.

Creates the role:

```python
call("PUT", "/_plugins/_security/api/roles/log_writer", {
    "cluster_permissions": ["cluster_monitor", "cluster_composite_ops"],
    "index_permissions": [{
        "index_patterns": ["logs-*"],
        "allowed_actions": ["indices_all"],
    }],
})
```

Maps Fluent Bit's IAM role to it:

```python
call("PUT", "/_plugins/_security/api/rolesmapping/log_writer", {
    "backend_roles": [FLUENTBIT_ROLE_ARN],
})
```

Installs the retention policy with an `ism_template` so it applies to every future `logs-*` index.

Each call is a `PUT` of the complete desired document, so running the script twice changes nothing. It also waits for the domain to answer before starting, because Terraform can report a domain as created slightly before it accepts requests.

Why does this run inside the cluster? The domain is private. A script on your laptop cannot reach it. A pod can.

### Reaching Dashboards

[scripts/dashboards.sh](../../scripts/dashboards.sh) and [scripts/dashboards.ps1](../../scripts/dashboards.ps1) start a small proxy pod running `socat` that forwards connections to the domain, then run `kubectl port-forward` so `https://localhost:8443` on your laptop reaches it. Both reconnect if the tunnel drops.

## See it yourself

```bash
kubectl -n logging get pods -o wide
```

One Fluent Bit pod per node.

```bash
kubectl -n logging logs ds/fluent-bit --tail=30
```

Open Dashboards (Git Bash):

```bash
bash scripts/dashboards.sh
```

Then `https://localhost:8443/_dashboards`, user `admin`, password from `terraform -chdir=terraform/platform output -raw opensearch_password`. Go to **Discover**.

![App logs](../screenshots/21-dashboards-app-logs.png)

Each row is one request. The columns come from the JSON fields the app wrote in Chapter 3, plus `kubernetes.pod_name` added by the Fluent Bit filter. The bar chart shows volume over time; the tall bars are the load tests.

![Errors](../screenshots/22-dashboards-errors.png)

The query `app.msg:request and app.status >= 400` finds failed requests. Note the `422`: the invalid-severity test from Chapter 3.

Generate a log and find it:

```bash
curl -s -X POST $ALB/api/incidents -H 'content-type: application/json' -d '{"title":"Find me in the logs","severity":"sev4"}'
```

Search `app.msg:"incident created"` and expand the newest row.

With the tunnel open, check the API directly (see section 5.3 of [TESTING.md](../TESTING.md)): cluster health, the index list, the ISM policy and the role mapping.

## Common mistakes

- **Two types for one field name.** The `app.status` problem. OpenSearch returned `mapper_parsing_exception`, and Fluent Bit retried the rejected record forever. See issue 7 in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md).
- **Shipping the shipper's own logs.** Creates a feedback loop.
- **No retention.** The disk fills and writes stop.
- **`403` from OpenSearch.** The IAM role is fine but the role mapping is missing. IAM permission and OpenSearch permission are separate layers; both must allow.
- **Logging health checks.** Probes hit every few seconds and drown real traffic. The app skips them.
- **Logging secrets or personal data.** Logs are widely readable and kept for days.
- **Reading a successful exit as success.** A deploy exited 0 while records were being rejected. The check that found it was searching OpenSearch for a specific line.

## Beyond this project

- **Metrics.** Numbers over time: request rate, error rate, latency, CPU. Cheaper and faster than logs for "is it healthy?". **Prometheus** collects them and **Grafana** charts them. The earlier project used both.
- **Traces.** One request followed across several services, showing where time went. **OpenTelemetry** is the standard.
- **The RED and USE methods.** RED for services: Rate, Errors, Duration. USE for resources: Utilisation, Saturation, Errors.
- **Alerting.** OpenSearch has an alerting plugin; Prometheus has Alertmanager. Alert on symptoms users feel, such as error rate.
- **Index templates.** Define mappings and settings before data arrives. Setting `number_of_replicas: 0` for `logs-*` would turn this domain green, and explicit mappings would prevent type conflicts.
- **Logstash and ELK.** Logstash is a heavier processor with rich transformations. ELK is Elasticsearch, Logstash, Kibana.
- **Grafana Loki.** Indexes only labels, not log content. Much cheaper to run, less powerful to search.
- **CloudWatch Logs and Container Insights.** AWS's built-in alternative.
- **Hot, warm and cold tiers.** Move older indices to cheaper storage before deleting.
- **Log sampling and levels.** At high volume, keep all errors and a fraction of successes.
- **Audit logs.** EKS control plane audit logs record who did what through the Kubernetes API.
- **Dashboards as code.** Saved searches and dashboards can be exported as JSON and re-imported, which matters here because the domain is destroyed each session.

## Check yourself

1. Trace a log line from `log.info(...)` to a row in Dashboards.
2. Why is Fluent Bit a DaemonSet?
3. What is dynamic mapping, and how did it cause a failure in this project?
4. Why is the cluster yellow, and is data at risk?
5. Fluent Bit has IAM permission to call the domain but gets `403`. What is missing?
6. Describe the chain from Kubernetes ServiceAccount to OpenSearch role.
7. Why does the bootstrap script run as a Job inside the cluster?
8. What does the ISM policy do, and what happens without one?

## References

- Fluent Bit manual: https://docs.fluentbit.io/manual
- Fluent Bit OpenSearch output: https://docs.fluentbit.io/manual/pipeline/outputs/opensearch
- OpenSearch documentation: https://docs.opensearch.org/latest/
- Index State Management: https://docs.opensearch.org/latest/im-plugin/ism/index/
- OpenSearch access control: https://docs.opensearch.org/latest/security/access-control/index/
- Dashboards Query Language: https://docs.opensearch.org/latest/dashboards/dql/
- Amazon OpenSearch Service developer guide: https://docs.aws.amazon.com/opensearch-service/latest/developerguide/what-is.html
- Fine-grained access control on AWS: https://docs.aws.amazon.com/opensearch-service/latest/developerguide/fgac.html
- AWS Signature Version 4: https://docs.aws.amazon.com/general/latest/gr/signature-version-4.html
- OpenTelemetry observability primer: https://opentelemetry.io/docs/concepts/observability-primer/
- Prometheus overview: https://prometheus.io/docs/introduction/overview/
- Grafana Loki: https://grafana.com/docs/loki/latest/
