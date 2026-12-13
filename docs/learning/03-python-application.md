# Chapter 3: The Python application

## Why it exists

An SRE platform needs something to run. This application is small on purpose, but it is written the way a service should be written to behave well in containers: configuration from the environment, logs as JSON on standard output, health endpoints, and tests.

All code is in [app/](../../app/).

## Core ideas

### What a web API is

An API (Application Programming Interface) here means a program that answers HTTP requests with JSON. A request has a **method** (what to do) and a **path** (to what):

| Method | Meaning | Example in this project |
|--------|---------|-------------------------|
| `GET` | Read | `GET /api/incidents` |
| `POST` | Create | `POST /api/incidents` |
| `PATCH` | Change part of something | `PATCH /api/incidents/3` |

The response carries a **status code**:

| Range | Meaning | Examples here |
|-------|---------|---------------|
| 2xx | Success | `200` OK, `201` Created |
| 4xx | The caller made a mistake | `404` not found, `422` invalid data |
| 5xx | The server failed | `500` crash, `502` bad gateway |

The 4xx/5xx split matters for reliability. A 4xx is the client's fault and does not count against your service. A 5xx is your fault.

### FastAPI

FastAPI is a Python framework for writing APIs. You write a normal function and decorate it with the method and path. FastAPI handles the HTTP details.

```python
@app.get("/healthz")
def healthz():
    return {"status": "ok"}
```

FastAPI runs inside a web server called **uvicorn**. Uvicorn listens on a port and passes requests to FastAPI.

### Validation with Pydantic

Never trust incoming data. Pydantic lets you describe the shape you expect, and rejects anything else before your code runs.

```python
class IncidentIn(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    severity: Literal["sev1", "sev2", "sev3", "sev4"]
    description: str = ""
```

Send `"severity": "sev9"` and FastAPI answers `422` on its own. You wrote no `if` statement.

### An ORM: SQLAlchemy

An ORM (Object-Relational Mapper) lets you work with database rows as Python objects. You describe a table as a class:

```python
class Incident(Base):
    __tablename__ = "incidents"

    id: Mapped[int] = mapped_column(primary_key=True)
    title: Mapped[str] = mapped_column(String(200))
    severity: Mapped[str] = mapped_column(String(10))
    status: Mapped[str] = mapped_column(String(20), default="open")
```

Then `session.add(incident)` followed by `session.commit()` becomes an SQL `INSERT`.

### Dependency injection

Several routes need a database session. FastAPI lets a route ask for one:

```python
def list_incidents(session: Session = Depends(get_session)):
```

`get_session` opens a session, hands it over, and closes it afterwards even if the route raises an error. The route never manages connections itself.

### Configuration from the environment

The database address and password are not in the code. They come from environment variables:

```python
def database_url() -> str:
    url = os.getenv("DATABASE_URL")
    if url:
        return url
    return "postgresql+psycopg://{user}:{password}@{host}:{port}/{name}".format(
        user=os.environ["DB_USER"], ...
    )
```

The same image therefore runs on a laptop (variables from `docker-compose.yml`), in tests (`DATABASE_URL` pointing at SQLite) and in the cluster (variables from a Kubernetes Secret). This is factor three of the Twelve-Factor App.

### Structured logging

A plain log line looks like this:

```
INFO request POST /api/incidents 201 took 3.1ms
```

A human can read it. A machine has to guess where each piece is. A **structured** log line is JSON:

```json
{"ts":"2026-11-16T14:49:54","level":"INFO","msg":"request","method":"POST","path":"/api/incidents","status":201,"duration_ms":3.1}
```

Now a log system can answer "show requests where status is 500 or more" or "average duration by path" with no parsing rules.

The application writes these to **standard output**, not to a file. In containers, the platform collects stdout. The application does not need to know where logs go. This is factor eleven of the Twelve-Factor App.

### Health endpoints

Kubernetes needs to ask a pod two different questions:

| Endpoint | Question | What it checks here |
|----------|----------|---------------------|
| `/healthz` (liveness) | Is the process alive, or should I restart it? | Returns `ok` and nothing else |
| `/readyz` (readiness) | Can it take traffic right now? | Runs `SELECT 1` on the database |

They must be different. If the database is down, the app is alive but not ready. Restarting the app would not help; it should simply stop receiving traffic until the database returns. If liveness checked the database, a database outage would make Kubernetes restart every pod in a loop.

## In this project

| File | Purpose |
|------|---------|
| [app/app/main.py](../../app/app/main.py) | Routes, validation models, JSON log formatter, request-logging middleware |
| [app/app/db.py](../../app/app/db.py) | Database URL, the `Incident` table class, session handling |
| [app/app/os_bootstrap.py](../../app/app/os_bootstrap.py) | Sets up OpenSearch (Chapter 10) |
| [app/migrations/](../../app/migrations/) | Schema migrations (Chapter 9) |
| [app/tests/test_api.py](../../app/tests/test_api.py) | Tests |
| [app/requirements.txt](../../app/requirements.txt) | Libraries the app needs |

### The request-logging middleware

**Middleware** is code that wraps every request. This one times the request and logs it:

```python
@app.middleware("http")
async def access_log(request: Request, call_next):
    start = time.perf_counter()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        return response
    finally:
        if request.url.path not in ("/healthz", "/readyz"):
            log.info("request", extra={"fields": {
                "method": request.method,
                "path": request.url.path,
                "status": status,
                "duration_ms": round((time.perf_counter() - start) * 1000, 2),
            }})
```

Three details are worth understanding:

- `status = 500` is set before the `try`. If the route crashes, the log still records a 500.
- The `finally` block runs whether the request succeeded or failed.
- Health checks are skipped. Kubernetes and the load balancer call them every few seconds; logging them would bury real traffic.

### A route, end to end

```python
@app.post("/api/incidents", response_model=IncidentOut, status_code=201)
def create_incident(body: IncidentIn, session: Session = Depends(get_session)):
    incident = Incident(**body.model_dump())
    session.add(incident)
    session.commit()
    log.info("incident created", extra={"fields": {"incident_id": incident.id, "severity": incident.severity}})
    return incident
```

`body: IncidentIn` triggers validation. `Depends(get_session)` supplies the database session. `response_model=IncidentOut` controls which fields are returned. `status_code=201` sets the success code.

### The tests

```python
os.environ["DATABASE_URL"] = "sqlite+pysqlite:///./test.db"

def test_validation_and_missing(client):
    assert client.post("/api/incidents", json={"title": "x", "severity": "sev9"}).status_code == 422
    assert client.patch("/api/incidents/999", json={"status": "resolved"}).status_code == 404
```

The tests swap PostgreSQL for SQLite (a database in a single file) by setting one environment variable. That works only because configuration comes from the environment. `TestClient` calls the app in-process, so no server needs to start.

## See it yourself

Run the tests (no AWS needed):

```bash
cd app && .venv/Scripts/python -m pytest -q
```

Run the whole app locally with a real PostgreSQL:

```bash
docker compose up --build
```

Then open `http://localhost:8000/docs`. FastAPI generates this interactive page from your code:

![API docs](../screenshots/20-api-docs.png)

Against the live platform:

![API calls](../screenshots/04-api.png)

Note the last command in that image: a bad severity returns `422`.

## Common mistakes

- **One log field with two types.** The request log wrote `status` as a number (`201`). An earlier version of the "incident updated" log wrote `status` as text (`"resolved"`). OpenSearch fixed the type on first sight and then rejected the other. The fix was renaming one to `incident_status`. See issue 7 in [TROUBLESHOOTING.md](../TROUBLESHOOTING.md). Treat log field names like an API contract.
- **Checking dependencies in the liveness probe.** Explained above: it turns a dependency outage into a restart storm.
- **Tests that pass while the container fails.** The tests here passed, yet the migration failed in the cluster with `No module named 'app'`. The tests never ran the `alembic` command. Test the exact command the container runs.
- **Writing logs to a file inside the container.** The file is lost when the container restarts, and the root filesystem here is read-only anyway.

## Beyond this project

- **Async routes.** FastAPI can handle many slow requests at once with `async def`. These routes are plain `def` because the database driver used is synchronous.
- **Authentication.** The API has none. Real services use API keys, OAuth 2.0 or JWT tokens.
- **Pagination.** `GET /api/incidents` returns every row. With thousands of rows you would return pages using `limit` and `offset`, or cursors.
- **Metrics endpoint.** A `/metrics` route for Prometheus exposing request counts and latency histograms. The log lines here hold the same data, but metrics are cheaper to query at scale.
- **Request IDs and tracing.** A unique ID per request, logged on every line, lets you follow one request across services. OpenTelemetry standardises this.
- **Graceful shutdown.** On `SIGTERM`, stop accepting new requests and finish the ones in flight. Chapter 13 shows why this project needs it.
- **Dependency pinning.** `requirements.txt` here uses minimum versions (`fastapi>=0.115`). Production builds pin exact versions and hashes so that today's build equals tomorrow's.
- **Linters and type checkers.** `ruff` and `mypy` catch errors before tests run.

## Check yourself

1. What status code does a request with `"severity": "sev9"` get, and which library produces it?
2. Why are `/healthz` and `/readyz` separate, and what does each check?
3. Why does the app log to standard output instead of a file?
4. How do the tests use SQLite when production uses PostgreSQL?
5. In the middleware, why is `status = 500` assigned before the `try`?
6. What went wrong with the `status` log field, and what general rule does it teach?

## References

- FastAPI tutorial: https://fastapi.tiangolo.com/tutorial/
- Pydantic documentation: https://docs.pydantic.dev/latest/
- SQLAlchemy 2.0 tutorial: https://docs.sqlalchemy.org/en/20/tutorial/
- pytest getting started: https://docs.pytest.org/en/stable/getting-started.html
- Python logging how-to: https://docs.python.org/3/howto/logging.html
- The Twelve-Factor App: https://12factor.net/
