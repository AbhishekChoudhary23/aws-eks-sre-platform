# Chapter 8: Helm

## Why it exists

A Kubernetes app is many YAML files: Deployment, Service, Ingress, HPA and more. Three problems appear quickly:

1. **Repetition.** The app name and labels are repeated in every file.
2. **Environments.** Dev wants 1 replica, production wants 4. You do not want two copies of every file.
3. **Lifecycle.** You want to install, upgrade and roll back the whole set as one unit, and to know which version is running.

**Helm** is the package manager for Kubernetes. It solves all three.

## Core ideas

### Chart, values, release

| Term | Meaning | Analogy |
|------|---------|---------|
| Chart | A folder of templated YAML plus default settings | An installer package |
| Values | The settings fed into the templates | The options you choose during install |
| Release | One installed instance of a chart in a cluster | An installed program |
| Revision | A numbered version of a release; every upgrade adds one | An entry in the update history |

One chart can be installed many times with different values. Each install is a separate release.

### Templates

A template is YAML with placeholders in double curly braces. Helm fills them in and sends the result to Kubernetes.

| Syntax | Meaning |
|--------|---------|
| `{{ .Values.replicaCount }}` | A value from `values.yaml` or `--set` |
| `{{ .Release.Name }}` | The name given at install time |
| `{{ .Chart.Version }}` | From `Chart.yaml` |
| `{{- if .Values.x }} ... {{- end }}` | Include a block only when a value is true |
| `{{ include "name" . }}` | Insert a named snippet |
| `{{ ... \| nindent 4 }}` | Pass the result through a function; here, indent by 4 spaces on a new line |
| `{{ required "msg" .Values.x }}` | Fail with a message when a value is missing |
| `{{ .Values.x \| quote }}` | Wrap in quotes |

The `-` inside `{{-` trims whitespace before the tag, which keeps the output tidy.

### Where values come from

In increasing priority:

1. `values.yaml` inside the chart (defaults).
2. A file passed with `-f my-values.yaml`.
3. Individual settings passed with `--set key=value`.

Later sources override earlier ones.

### Hooks

Sometimes a step must happen at a specific moment in a release. A **hook** is a normal Kubernetes object, usually a Job, with an annotation saying when to run it:

| Hook | Runs |
|------|------|
| `pre-install` | Before anything is created on first install |
| `pre-upgrade` | Before an upgrade changes anything |
| `post-install`, `post-upgrade` | After everything is applied |
| `pre-delete`, `post-delete` | Around uninstall |

If a `pre-` hook fails, Helm stops. Nothing else is applied. That property is exactly what a database migration needs.

### Commands

| Command | Purpose |
|---------|---------|
| `helm upgrade --install <release> <chart>` | Install if absent, upgrade if present. The idempotent form |
| `helm list -A` | Releases in all namespaces |
| `helm status <release>` | Current state |
| `helm history <release>` | All revisions |
| `helm rollback <release> [revision]` | Return to an earlier revision |
| `helm uninstall <release>` | Remove it |
| `helm template <chart>` | Render to YAML without touching a cluster |
| `helm lint <chart>` | Check a chart for errors |
| `helm get values <release>` | Values a release was installed with |
| `helm get manifest <release>` | The exact YAML that was applied |

## In this project

### The chart layout

[helm/incident-desk/](../../helm/incident-desk/):

```
Chart.yaml              name and version of the chart
values.yaml             default settings
templates/
  _helpers.tpl          reusable snippets (not rendered as an object)
  deployment.yaml       the API Deployment
  service.yaml          Service, PDB, HPA, Ingress
  jobs.yaml             migration hook and OpenSearch bootstrap hook
```

Files beginning with an underscore hold helper definitions and produce no Kubernetes object.

### values.yaml

[values.yaml](../../helm/incident-desk/values.yaml), shortened:

```yaml
image:
  repository: ""   # set by scripts/up.sh to the ECR repository URL
  tag: ""

resources:
  requests: { cpu: 100m, memory: 128Mi }
  limits: { memory: 256Mi }

autoscaling:
  enabled: true
  minReplicas: 2
  maxReplicas: 4
  targetCPUUtilizationPercentage: 70

database:
  secretName: incident-desk-db

opensearch:
  enabled: false
  endpoint: ""
  fluentbitRoleArn: ""
  retentionDays: 3
```

Everything a deployer might change is here, with a comment. The templates hold structure; values hold decisions.

### Helpers

[_helpers.tpl](../../helm/incident-desk/templates/_helpers.tpl):

```yaml
{{- define "incident-desk.selector" -}}
app.kubernetes.io/name: incident-desk
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "incident-desk.image" -}}
{{ required "image.repository is required" .Values.image.repository }}:{{ required "image.tag is required" .Values.image.tag }}
{{- end }}
```

The selector labels are defined once and reused by the Deployment, Service, PDB and topology spread. In Chapter 6 you learned that a label mismatch silently breaks a Service. Defining labels in one place removes that risk.

`required` makes the install fail immediately with a clear message when the image is not set, instead of creating a pod that cannot pull.

The security context is also a helper, shared by the API container and both Jobs.

### A conditional

From [deployment.yaml](../../helm/incident-desk/templates/deployment.yaml):

```yaml
spec:
  {{- if not .Values.autoscaling.enabled }}
  replicas: {{ .Values.replicaCount }}
  {{- end }}
```

`replicas` is written only when autoscaling is off. This is the "do not fight the HPA" rule from Chapter 6, expressed in the template.

### The migration hook

From [jobs.yaml](../../helm/incident-desk/templates/jobs.yaml):

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ .Release.Name }}-migrate
  annotations:
    helm.sh/hook: pre-install,pre-upgrade
    helm.sh/hook-weight: "0"
    helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded
spec:
  backoffLimit: 3
  activeDeadlineSeconds: 300
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: migrate
          image: {{ include "incident-desk.image" . }}
          command: ["alembic", "upgrade", "head"]
          envFrom:
            - secretRef:
                name: {{ .Values.database.secretName }}
```

What each part does:

- `pre-install,pre-upgrade`: run before the Deployment is created or changed. New code never starts against an old schema.
- `hook-delete-policy`: delete the previous Job before creating a new one (Job names must be unique), and delete this one after success. A failed Job is kept so you can read its logs.
- `backoffLimit: 3`: retry up to three times. This is why the failure message said `failed: 4/1`: one attempt plus three retries.
- `activeDeadlineSeconds: 300`: give up after five minutes instead of hanging the deploy.
- `command`: overrides the image's default `CMD`, so the same image runs the migration instead of the web server.

**Why a hook and not an init container?** An init container runs in *every* pod. With four replicas, four migrations would race. A hook runs once per release.

### The post-upgrade hook

The second Job in the same file runs `python -m app.os_bootstrap` after the release is applied, and only when `opensearch.enabled` is true. It prepares OpenSearch for Fluent Bit (Chapter 10).

### How the script calls Helm

From [scripts/up.sh](../../scripts/up.sh):

```bash
helm upgrade --install "$RELEASE" "$ROOT/helm/incident-desk" \
  --namespace "$APP_NS" \
  --set image.repository="$ECR_URL" \
  --set-string image.tag="$IMAGE_TAG" \
  --set opensearch.enabled=true \
  --set opensearch.endpoint="$OS_ENDPOINT" \
  --set opensearch.fluentbitRoleArn="$FLUENTBIT_ROLE" \
  --wait --timeout 15m
```

- `--set-string` forces the tag to stay text. The tag is all digits (`20261116194500`), and plain `--set` would turn it into a number and render it in scientific notation.
- `--wait` makes Helm block until pods are ready, so the script's next step can rely on the app being up.

### Community charts

The project also installs two charts written by others:

- `eks/aws-load-balancer-controller`
- `fluent/fluent-bit`, configured through [helm/values/fluent-bit.yaml](../../helm/values/fluent-bit.yaml)

Using someone else's chart means reading its `values.yaml` to learn which settings exist, then overriding only what you need.

## See it yourself

![Helm releases](../screenshots/02-workloads.png)

Render the chart without a cluster and read the output:

```bash
helm template demo helm/incident-desk --set image.repository=example --set-string image.tag=1
```

Prove `required` works by leaving the image out:

```bash
helm template demo helm/incident-desk
```

It fails with `image.repository is required`.

Check the chart:

```bash
helm lint helm/incident-desk --set image.repository=x --set image.tag=1
```

Against the live platform:

```bash
helm -n app history incident-desk
```

Each row is one deploy. Revision 1 is the failed first install.

```bash
helm -n app get values incident-desk
```

```bash
helm -n app get manifest incident-desk
```

Roll back to the previous revision (the migration hook runs again first):

```bash
helm -n app rollback incident-desk
```

The end of a successful deploy:

![up.sh finishing](../screenshots/12-up-finished.png)

And the failed one, which is the hook doing its job by stopping the release:

![Migration failure](../screenshots/11-debug-migration.png)

## Common mistakes

- **Indentation.** YAML is whitespace-sensitive and templates make it easy to break. `nindent` exists for this. Run `helm template` and read the output.
- **Numeric-looking strings.** Use `--set-string` for tags and IDs.
- **Reading only Helm's error.** `Job Failed` is a summary. The cause is in `kubectl logs job/<name>`.
- **Upgrading a chart that regenerates certificates.** The load balancer controller issue from Chapter 7.
- **Rollback does not undo a migration.** Helm restores Kubernetes objects. The database keeps the new schema. Migrations must therefore be backward compatible (Chapter 9).
- **Hooks are not part of the release.** `helm uninstall` does not remove hook objects unless a delete policy says so.

## Beyond this project

- **Chart dependencies.** A chart can pull in other charts as subcharts through `Chart.yaml`.
- **`helm test`.** Hooks annotated `test` that verify a release works.
- **Values schemas.** A `values.schema.json` validates values before rendering.
- **OCI registries.** Charts can be stored in ECR like images.
- **Helmfile and Argo CD.** Tools that manage many releases declaratively. Argo CD watches Git and applies changes; the earlier project used it.
- **Kustomize.** A template-free alternative that patches plain YAML. Built into `kubectl`.
- **`helm diff` plugin.** Shows what an upgrade would change, like `terraform plan`.
- **Secrets in Helm.** Values passed with `--set` are stored in the release record. Use External Secrets or sealed secrets for sensitive data.
- **Library charts.** Charts that contain only helpers, shared across a company.

## Check yourself

1. Define chart, values, release and revision.
2. In what order of priority are values applied?
3. Why is the migration a `pre-upgrade` hook and not an init container?
4. What does `hook-delete-policy: before-hook-creation,hook-succeeded` do, and why is a failed Job kept?
5. Why does the deploy script use `--set-string` for the image tag?
6. After `helm rollback`, what is rolled back and what is not?
7. How do you see the exact YAML Helm would apply without a cluster?

## References

- Using Helm: https://helm.sh/docs/intro/using_helm/
- Chart template guide: https://helm.sh/docs/chart_template_guide/
- Chart hooks: https://helm.sh/docs/topics/charts_hooks/
- Chart best practices: https://helm.sh/docs/chart_best_practices/
- Argo CD: https://argo-cd.readthedocs.io/en/stable/
