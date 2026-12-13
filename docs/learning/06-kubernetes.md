# Chapter 6: Kubernetes

## Why it exists

Docker runs one container on one machine. Real services need more: several copies across several machines, automatic restart when one dies, more copies when traffic rises, new versions rolled out without downtime, and a stable address even as copies come and go.

Kubernetes does all of that. You tell it the state you want ("three copies of this image, reachable on port 80") and it works continuously to keep reality matching.

This chapter covers Kubernetes itself. Chapter 7 covers what Amazon EKS adds.

## Core ideas

### The reconciliation loop

This is the one idea to understand above all others. For every object, a **controller** runs a loop:

1. Read the desired state (what you declared).
2. Read the actual state (what exists).
3. If they differ, act to close the gap.
4. Repeat forever.

You delete a pod; the controller sees two instead of three; it starts another. Nobody ran a command. Almost every Kubernetes behaviour is this loop.

### Cluster, control plane, nodes

A **cluster** has two parts:

- The **control plane**: the API server (everything talks to it), `etcd` (the database of desired state), the scheduler (decides which node runs each pod), and controllers.
- **Nodes**: the machines that run your containers. Each runs a `kubelet` (an agent that starts containers when told) and a container runtime.

### Pod

A **pod** is the smallest unit Kubernetes runs: one or more containers that share an IP address. Usually one container. Each pod gets its own IP.

Pods are **disposable**. They are created and destroyed constantly, and a replacement has a new name and a new IP. Never rely on a specific pod.

### Deployment

You rarely create pods directly. A **Deployment** says "keep N identical pods running from this template". It creates a **ReplicaSet**, which creates the pods.

When you change the image, the Deployment performs a **rolling update**: start a new pod, wait until it is ready, stop an old one, repeat. Users see no downtime.

### Labels and selectors

A **label** is a key-value tag on an object, such as `app.kubernetes.io/name: incident-desk`. A **selector** finds objects by label. This is how a Deployment knows which pods are its own and how a Service knows where to send traffic. Nothing is linked by name; everything is linked by labels.

### Service

Pods change IP whenever they restart. A **Service** gives a stable name and IP that forwards to whichever pods currently match its selector.

Inside the cluster, the Service `incident-desk-api` in namespace `app` is reachable at `http://incident-desk-api` from the same namespace, or `http://incident-desk-api.app.svc.cluster.local` from anywhere. Cluster DNS (CoreDNS) provides the name.

The type used here is `ClusterIP`: reachable only from inside the cluster.

### Ingress

An **Ingress** describes how HTTP traffic from outside reaches a Service: "requests for path `/` go to Service `incident-desk-api`". An Ingress by itself does nothing. An **ingress controller** reads it and configures a real load balancer. On EKS that controller creates an AWS ALB (Chapter 7).

### Namespace

A **namespace** is a folder for objects. Names must be unique within one. This cluster uses `app`, `logging` and `kube-system`.

### Secret and ConfigMap

- A **Secret** holds sensitive values such as passwords.
- A **ConfigMap** holds non-sensitive configuration.

Both can be given to a pod as environment variables or files. A Secret is only base64-encoded by default, not encrypted, so access to Secrets must be restricted.

### Probes

Kubernetes checks each container by calling it:

| Probe | Question | If it fails |
|-------|----------|-------------|
| Liveness | Is it stuck? | Restart the container |
| Readiness | Can it serve traffic now? | Remove it from the Service until it passes |
| Startup | Has it finished starting? | Hold the other probes off until it passes |

### Requests and limits

- A **request** is what a container is guaranteed. The scheduler uses it to pick a node with room.
- A **limit** is the most it may use. Exceed a memory limit and the container is killed (`OOMKilled`). Exceed a CPU limit and it is slowed down.

CPU is measured in millicores: `100m` is one tenth of a core. Memory uses `Mi` (mebibytes).

### Horizontal Pod Autoscaler

An **HPA** watches a metric and changes a Deployment's replica count. "Keep average CPU at 70% of the request; between 2 and 4 pods." It needs **metrics-server** installed to read CPU usage.

The percentage is relative to the *request*. With a request of `100m`, a pod using `650m` shows 650%.

### PodDisruptionBudget

Nodes get drained for upgrades. A **PDB** limits how many pods of an app may be down at once during such planned disruptions. It does not protect against crashes.

### Job and DaemonSet

- A **Job** runs a pod to completion, once. Used here for the database migration.
- A **DaemonSet** runs one pod on every node. Used here for Fluent Bit, because every node has log files to read.

### Security context

Settings that restrict what a container may do: run as a non-root user, forbid gaining privileges, make the filesystem read-only, drop Linux capabilities.

## In this project

The manifests are templates in [helm/incident-desk/templates/](../../helm/incident-desk/templates/). Chapter 8 explains the `{{ }}` parts. Read them here for the Kubernetes content.

### The Deployment

From [deployment.yaml](../../helm/incident-desk/templates/deployment.yaml), simplified:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: incident-desk-api
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: incident-desk
  template:
    metadata:
      labels:
        app.kubernetes.io/name: incident-desk
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
      containers:
        - name: api
          image: <ecr-url>:<tag>
          ports:
            - name: http
              containerPort: 8000
          envFrom:
            - secretRef:
                name: incident-desk-db
          readinessProbe:
            httpGet: { path: /readyz, port: http }
            periodSeconds: 10
          livenessProbe:
            httpGet: { path: /healthz, port: http }
            periodSeconds: 20
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits: { memory: 256Mi }
          securityContext:
            runAsNonRoot: true
            runAsUser: 10001
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: { drop: ["ALL"] }
```

Points to notice:

- **No `replicas` field.** The HPA owns the replica count. If the Deployment also set it, each deploy would reset the count and fight the autoscaler.
- **`selector.matchLabels` equals the pod template's labels.** That is the link between Deployment and pods.
- **`topologySpreadConstraints`** asks the scheduler to spread pods across nodes, so one node failing does not take every copy.
- **`envFrom.secretRef`** turns every key in the Secret into an environment variable. This is how `DB_HOST` and `DB_PASSWORD` reach the code from Chapter 3.
- **The two probes** point at the two endpoints from Chapter 3.
- **A memory limit but no CPU limit.** A common choice: memory overuse must be stopped, while CPU limits cause throttling that hurts latency.
- **`readOnlyRootFilesystem`** is why the Dockerfile disabled `.pyc` files.

### Service, PDB, HPA and Ingress

All in [service.yaml](../../helm/incident-desk/templates/service.yaml).

```yaml
kind: Service
spec:
  type: ClusterIP
  selector:
    app.kubernetes.io/name: incident-desk
  ports:
    - name: http
      port: 80
      targetPort: http
```

The Service listens on port 80 and forwards to the container port named `http` (8000).

```yaml
kind: HorizontalPodAutoscaler
spec:
  scaleTargetRef: { kind: Deployment, name: incident-desk-api }
  minReplicas: 2
  maxReplicas: 4
  metrics:
    - type: Resource
      resource:
        name: cpu
        target: { type: Utilization, averageUtilization: 70 }
```

```yaml
kind: PodDisruptionBudget
spec:
  maxUnavailable: 1
```

```yaml
kind: Ingress
metadata:
  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip
    alb.ingress.kubernetes.io/healthcheck-path: /healthz
spec:
  ingressClassName: alb
```

The annotations are instructions to the AWS controller (Chapter 7).

### The Secret

Created by [scripts/up.sh](../../scripts/up.sh) from Terraform outputs:

```bash
kubectl -n "$APP_NS" create secret generic incident-desk-db \
  --from-literal=DB_HOST="$(tf_out platform db_host)" \
  ...
  --dry-run=client -o yaml | kubectl apply -f -
```

`--dry-run=client -o yaml | kubectl apply -f -` is a standard trick. `kubectl create` fails if the object exists. Generating YAML and piping it to `apply` works both the first time and every later time.

### A plain pod

[k8s/psql-client.yaml](../../k8s/psql-client.yaml) is a bare Pod with no Deployment: a throwaway database client. It shows `valueFrom.secretKeyRef`, which maps one Secret key to one differently named variable (`DB_HOST` becomes `PGHOST`).

## See it yourself

![Cluster](../screenshots/01-cluster.png)

![Workloads](../screenshots/02-workloads.png)

The everyday commands:

```bash
kubectl get pods -n app -o wide
```

```bash
kubectl -n app describe pod <pod-name>
```

`describe` shows events at the bottom. That is the first place to look when a pod will not start.

```bash
kubectl -n app logs deploy/incident-desk-api --tail=20
```

```bash
kubectl -n app exec -it deploy/incident-desk-api -- sh
```

```bash
kubectl -n app get events --sort-by=.lastTimestamp
```

```bash
kubectl top pods -n app
```

Watch the reconciliation loop work. Delete a pod and list again:

```bash
kubectl -n app delete pod <pod-name>
```

A new pod with a new name appears within seconds.

Watch autoscaling. The load test and its result:

![HPA](../screenshots/08-hpa.png)

CPU reached 649% of the 100m request, and replicas went from 2 to 4, the configured maximum.

See what the Service currently points at:

```bash
kubectl -n app get endpointslices
```

Understand any field without leaving the terminal:

```bash
kubectl explain deployment.spec.strategy
```

## Common mistakes

- **Selector and labels do not match.** The Service has no endpoints and returns errors, with no warning.
- **Setting `replicas` alongside an HPA.** They fight.
- **No requests.** The scheduler packs pods blindly, and the HPA cannot calculate a percentage.
- **Memory limit too low.** The container is `OOMKilled` and restarts in a loop. `kubectl describe pod` shows the reason.
- **Assuming a deleted pod drains gracefully.** It does not by default. Chapter 13 covers the `502` this caused.
- **A stale kubeconfig.** `kubectl` pointing at a deleted cluster fails with `no such host`. Check with `kubectl config current-context`.

## Beyond this project

- **ConfigMaps.** Not used here; all configuration comes through Secrets and Helm values.
- **StatefulSets and PersistentVolumes.** For pods that need a stable identity and disk, such as databases. This project avoids them by using RDS and OpenSearch Service.
- **NetworkPolicy.** Firewall rules between pods. By default every pod can reach every other pod. A planned addition.
- **RBAC.** Roles and RoleBindings control who can do what through the API. Fluent Bit's chart creates a role allowing it to read pod metadata.
- **Rolling update tuning.** `maxSurge` and `maxUnavailable` control the pace of a rollout.
- **Init containers and sidecars.** Extra containers that run before, or alongside, the main one.
- **CronJobs.** Jobs on a schedule. The planned database backup would be one.
- **Taints, tolerations and affinity.** Control which pods may run on which nodes. Fluent Bit's values tolerate every taint so it runs on all nodes.
- **Vertical Pod Autoscaler and Cluster Autoscaler.** Resize pods, or add nodes when pods do not fit.
- **Pod Security Standards.** Named security levels (`privileged`, `baseline`, `restricted`) enforced per namespace. This app's security context meets `restricted`.
- **Operators and CRDs.** Extending Kubernetes with new object types and controllers.
- **Service types.** `NodePort` and `LoadBalancer` expose a Service outside the cluster without an Ingress.

## Check yourself

1. Explain the reconciliation loop in three sentences.
2. Why do you create a Deployment instead of pods?
3. What links a Service to its pods?
4. A pod is `Running` but receives no traffic. Which probe is failing, and what does that probe check in this project?
5. The HPA shows `cpu: 649%/70%`. What is the 649% a percentage of?
6. Why does the Deployment have no `replicas` field?
7. What does a PodDisruptionBudget protect against, and what does it not protect against?
8. Why is Fluent Bit a DaemonSet and the migration a Job?

## References

- Kubernetes concepts: https://kubernetes.io/docs/concepts/
- Kubernetes basics interactive tutorial: https://kubernetes.io/docs/tutorials/kubernetes-basics/
- Deployments: https://kubernetes.io/docs/concepts/workloads/controllers/deployment/
- Services: https://kubernetes.io/docs/concepts/services-networking/service/
- Ingress: https://kubernetes.io/docs/concepts/services-networking/ingress/
- Probes: https://kubernetes.io/docs/concepts/configuration/liveness-readiness-startup-probes/
- Horizontal Pod Autoscaling: https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/
- PodDisruptionBudgets: https://kubernetes.io/docs/tasks/run-application/configure-pdb/
- Pod Security Standards: https://kubernetes.io/docs/concepts/security/pod-security-standards/
- Network policies: https://kubernetes.io/docs/concepts/services-networking/network-policies/
- kubectl quick reference: https://kubernetes.io/docs/reference/kubectl/quick-reference/
- Debugging applications: https://kubernetes.io/docs/tasks/debug/debug-application/
