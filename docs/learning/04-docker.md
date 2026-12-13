# Chapter 4: Docker

## Why it exists

"It works on my machine" is the oldest problem in software. Your laptop has Python 3.12 and certain libraries; the server has something else. Docker solves this by packaging the program together with everything it needs, so the same package runs the same way everywhere.

## Core ideas

### Image and container

- An **image** is a read-only package: a small Linux filesystem, your code, your libraries, and the command to start. Think of it as a recipe plus all ingredients, frozen.
- A **container** is a running instance of an image. You can start many containers from one image.

A container is not a virtual machine. A VM carries its own operating system kernel. A container shares the host's kernel and is just an isolated process. That is why containers start in under a second and use little memory.

### Dockerfile

A **Dockerfile** is the list of steps to build an image. The main instructions:

| Instruction | Meaning |
|-------------|---------|
| `FROM` | The base image to start from |
| `WORKDIR` | The directory later steps run in |
| `COPY` | Copy files from your computer into the image |
| `RUN` | Run a command while building (for example, install libraries) |
| `ENV` | Set an environment variable |
| `USER` | Which user the container runs as |
| `EXPOSE` | Document which port the app listens on |
| `CMD` | The command to run when a container starts |

### Layers and caching

Each instruction creates a **layer**. Docker caches layers. If a layer's inputs have not changed, Docker reuses it instead of rebuilding.

This makes instruction order matter. Put things that change rarely first. Dependencies change rarely; your code changes constantly. So copy `requirements.txt` and install libraries *before* copying the code. Then a code change reuses the cached library layer, and the build takes seconds instead of minutes.

### Multi-stage builds

Building software needs tools (compilers, pip caches) that running it does not. A **multi-stage build** uses one image to build and a second, clean image to run. Only the results are copied across. The final image is smaller and contains less for an attacker to use.

### Registries and tags

A **registry** stores images so other machines can download them. Docker Hub is the public one. This project uses **Amazon ECR**, a private registry in your AWS account.

An image name has parts:

```
<account-id>.dkr.ecr.ap-south-1.amazonaws.com/incident-desk-api:20261116194500
└──────────── registry ─────────────────────┘ └─── repository ──┘ └─── tag ────┘
```

A **tag** names a version. The tag `latest` is a trap: it means "whatever was pushed last", so two machines pulling `latest` an hour apart can run different code. This project tags every build with a timestamp, and the repository is set to **immutable**, meaning a tag can never be overwritten.

## In this project

### The application image

[app/Dockerfile](../../app/Dockerfile):

```dockerfile
FROM python:3.12-slim AS build
WORKDIR /build
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN useradd --uid 10001 --no-create-home appuser
COPY --from=build /install /usr/local
WORKDIR /srv
COPY alembic.ini .
COPY migrations ./migrations
COPY app ./app
USER 10001
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
```

Line by line:

- `FROM python:3.12-slim AS build` starts the first stage and names it `build`. `slim` is a small variant of the Python image.
- `COPY requirements.txt .` then `RUN pip install` installs libraries into `/install`. Because only `requirements.txt` was copied, this layer is reused until dependencies change.
- The second `FROM` starts a fresh image. Nothing from the first stage is in it yet.
- `PYTHONUNBUFFERED=1` makes Python write log lines immediately instead of holding them in a buffer. Without it, logs can appear late or be lost on a crash.
- `PYTHONDONTWRITEBYTECODE=1` stops Python writing `.pyc` cache files. Needed because the container's filesystem will be read-only in Kubernetes.
- `useradd --uid 10001` creates an unprivileged user. `USER 10001` makes the container run as that user, not as root. If the app is compromised, the attacker is not root.
- `COPY --from=build /install /usr/local` brings only the installed libraries across.
- `CMD` starts uvicorn listening on all interfaces (`0.0.0.0`), which a container needs so traffic from outside the container can reach it.

The same image is used for three jobs: the API, the migration Job (`alembic upgrade head`), and the OpenSearch bootstrap Job (`python -m app.os_bootstrap`). Kubernetes overrides `CMD` for the last two.

### .dockerignore

[app/.dockerignore](../../app/.dockerignore) lists what must not be copied into the image: tests, the virtual environment, caches. This keeps the image small and stops local junk from invalidating the cache.

### docker-compose for local development

[docker-compose.yml](../../docker-compose.yml) starts three containers with one command:

```yaml
services:
  db:
    image: postgres:18
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U incident_app -d incidents"]

  migrate:
    build: ./app
    command: ["alembic", "upgrade", "head"]
    depends_on:
      db:
        condition: service_healthy

  api:
    build: ./app
    ports:
      - "8000:8000"
    depends_on:
      migrate:
        condition: service_completed_successfully
```

The order is enforced: the database must be healthy, then the migration must finish, then the API starts. This mirrors what Helm does in the cluster (Chapter 8), so you can rehearse the same sequence for free on your laptop.

### Build and push in the deploy script

From [scripts/up.sh](../../scripts/up.sh):

```bash
IMAGE_TAG="$(date +%Y%m%d%H%M%S)"
aws ecr get-login-password | docker login --username AWS --password-stdin "${ECR_URL%%/*}"
docker build --platform linux/amd64 -t "$ECR_URL:$IMAGE_TAG" "$ROOT/app"
docker push "$ECR_URL:$IMAGE_TAG"
```

- `aws ecr get-login-password` fetches a temporary password, valid for 12 hours, and pipes it to `docker login`. No password is stored.
- `--platform linux/amd64` builds for the CPU type of the cluster nodes. Without it, a build on an ARM laptop would produce an image the nodes cannot run.

### A second image: the Ansible control node

[ansible/Dockerfile](../../ansible/Dockerfile) packages Ansible, the AWS libraries and the Session Manager plugin. Ansible does not run on native Windows, so the project runs it from a container. This is Docker solving the "works on my machine" problem for a tool instead of an app.

### The repository definition

[terraform/bootstrap/main.tf](../../terraform/bootstrap/main.tf):

```hcl
resource "aws_ecr_repository" "api" {
  name                 = "${var.project}-api"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}
```

A lifecycle policy next to it keeps only the last five images, so storage costs stay near zero.

## See it yourself

Build and inspect locally:

```bash
docker build -t incident-desk-api:local app
```

```bash
docker image ls incident-desk-api
```

```bash
docker history incident-desk-api:local
```

`docker history` shows each layer and its size. Find the library layer and the code layer.

Check which user the container runs as:

```bash
docker run --rm incident-desk-api:local id
```

Expect `uid=10001`.

List what is in ECR:

```bash
aws ecr describe-images --repository-name incident-desk-api --region ap-south-1 --query "imageDetails[].[imageTags[0],imageSizeInBytes,imagePushedAt]" --output table
```

The end of a deploy run. By this point the image has been built, pushed to ECR with a new timestamp tag, and rolled out by Helm (`REVISION: 4` is the fourth image deployed):

![up.sh finishing](../screenshots/12-up-finished.png)

The same image runs locally and in the cluster. The API's own documentation page, served from inside the container:

![API docs](../screenshots/20-api-docs.png)

See which image the cluster is running:

```bash
kubectl -n app get deploy incident-desk-api -o jsonpath="{.spec.template.spec.containers[0].image}"
```

## Common mistakes

- **Copying code before installing dependencies.** Every code change then reinstalls every library.
- **Running as root.** The default. Always add a `USER` line.
- **Using `latest`.** You lose the ability to say which version is running and to roll back.
- **Baking secrets into an image.** Anyone who can pull the image can read them. Pass secrets at run time.
- **Forgetting `0.0.0.0`.** An app listening on `127.0.0.1` inside a container is unreachable from outside it.
- **Building for the wrong CPU.** The pod fails with `exec format error`.

## Beyond this project

- **Image scanning.** `scan_on_push = true` is set, so ECR checks each image for known vulnerabilities. View findings with `aws ecr describe-image-scan-findings`. Tools such as Trivy do the same in CI.
- **Distroless and Alpine bases.** Even smaller base images with no shell or package manager. Smaller attack surface, harder to debug.
- **BuildKit and buildx.** The modern build engine. Supports building for several CPU types at once and mounting caches during the build.
- **Image signing.** Tools such as cosign prove an image came from your pipeline.
- **Container runtimes.** Kubernetes nodes use `containerd`, not Docker itself. Images built by Docker work because both follow the OCI standard.
- **Volumes and networks.** How containers persist data and talk to each other outside Kubernetes. Compose creates both automatically.
- **Health checks in a Dockerfile.** `HEALTHCHECK` exists, but Kubernetes ignores it and uses its own probes.
- **SBOM.** A Software Bill of Materials lists every package in an image, used for supply-chain audits.

## Check yourself

1. What is the difference between an image and a container?
2. Why is `requirements.txt` copied and installed before the application code?
3. What does a multi-stage build leave out of the final image, and why does that matter?
4. Why is `latest` a poor tag for deployments? What does this project use?
5. What does `USER 10001` protect against?
6. Why does the project have an Ansible Dockerfile?

## References

- Docker get started: https://docs.docker.com/get-started/
- Multi-stage builds: https://docs.docker.com/build/building/multi-stage/
- Dockerfile best practices: https://docs.docker.com/build/building/best-practices/
- Docker Compose: https://docs.docker.com/compose/
- Amazon ECR user guide: https://docs.aws.amazon.com/AmazonECR/latest/userguide/what-is-ecr.html
