# Chapter 9: The database

## Why it exists

Pods are disposable. Anything stored inside one disappears when it restarts. Data that must survive lives in a database outside the pods. Keeping the application **stateless** and the data in one managed place is what allows pods to be killed, scaled and replaced freely.

## Core ideas

### Relational databases and SQL

A relational database stores data in **tables** of **rows** and **columns**. Each column has a type. **SQL** is the language for working with it:

| Statement | Purpose | Example |
|-----------|---------|---------|
| `SELECT` | Read rows | `select * from incidents where status = 'open';` |
| `INSERT` | Add a row | `insert into incidents (title, severity) values ('x', 'sev2');` |
| `UPDATE` | Change rows | `update incidents set status = 'resolved' where id = 3;` |
| `DELETE` | Remove rows | `delete from incidents where id = 3;` |
| `CREATE TABLE` | Define a table | Run by the migration |

Useful vocabulary:

- **Primary key**: a column that uniquely identifies a row. Here, `id`.
- **Index**: a lookup structure that makes searches on a column fast. The primary key has one automatically.
- **Transaction**: a group of changes that all succeed or all fail together. `session.commit()` in the app ends one.
- **Schema**: the set of tables and columns. The shape of the data.

**PostgreSQL** is the open-source database used here.

### Amazon RDS

**Relational Database Service** runs the database server for you. AWS handles installation, patching, backups, storage and failover. You get a hostname and port.

What you still own: the schema, the queries, who can connect, and the instance size.

Terms used in this project:

| Term | Meaning |
|------|---------|
| Instance class | The server size. `db.t4g.micro`: 2 vCPUs, 1 GiB memory, ARM processor |
| DB subnet group | The list of subnets RDS may place the instance in |
| Multi-AZ | A standby copy in a second AZ with automatic failover. Off here, to save cost |
| Storage encryption | Data encrypted on disk. On here |
| Publicly accessible | Whether it gets a public address. Off here |

### Schema migrations

The schema changes over time: a new column, a new table. A **migration** is a small versioned script describing one change. A migration tool applies them in order and records which have run.

Why not let the app create tables at startup? With four pods starting together, four processes would try to change the schema at once. And you would have no record of how the schema reached its current shape.

**Alembic** is the migration tool for SQLAlchemy. It keeps a table called `alembic_version` holding the ID of the last migration applied. `alembic upgrade head` runs whatever is newer than that.

### Connection pooling

Opening a database connection is slow: a network handshake, TLS negotiation, authentication. A **connection pool** keeps a handful open and lends them to requests.

SQLAlchemy keeps up to 5 per process by default. With 4 pods that is up to 20 connections held open. A database has a connection limit, so pool size multiplied by pod count must stay below it. On a small instance this becomes a real constraint when you scale out.

### Encryption in transit

The connection between app and database crosses the network, so it is encrypted with **TLS**. RDS supports this by default. Combined with storage encryption, the data is protected both while moving and at rest.

## In this project

### The RDS instance

[terraform/platform/rds.tf](../../terraform/platform/rds.tf):

```hcl
resource "aws_db_instance" "main" {
  identifier     = "${var.project}-db"
  engine         = "postgres"
  engine_version = var.db_engine_version     # 18
  instance_class = var.db_instance_class     # db.t4g.micro

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = var.db_name                     # incidents
  username = var.db_username                 # incident_app
  password = random_password.db.result

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period = 0
  skip_final_snapshot     = true
  deletion_protection     = false
}
```

Three settings here are right for a disposable lab and wrong for production. Know which:

| Setting | Here | Production |
|---------|------|------------|
| `backup_retention_period` | `0` (no backups) | 7 to 35 days |
| `skip_final_snapshot` | `true` | `false` |
| `deletion_protection` | `false` | `true` |
| `multi_az` | `false` | `true` |

They are set this way so `terraform destroy` finishes quickly and leaves nothing billing. Data is rebuilt by the migration on the next `up.sh`.

### Network access

The subnet group lists the two private subnets. The security group allows port 5432 from only two sources (Chapter 2):

```hcl
security_groups = [local.node_sg, aws_security_group.ops.id]
```

Your laptop is not one of them. That is why you need a client inside the network.

### The table definition and the migration

The model, in [app/app/db.py](../../app/app/db.py), describes the table for the application. The migration, in [app/migrations/versions/0001_create_incidents.py](../../app/migrations/versions/0001_create_incidents.py), creates it:

```python
revision = "0001"
down_revision = None

def upgrade() -> None:
    op.create_table(
        "incidents",
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("title", sa.String(200), nullable=False),
        sa.Column("severity", sa.String(10), nullable=False),
        sa.Column("status", sa.String(20), nullable=False, server_default="open"),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
    )

def downgrade() -> None:
    op.drop_table("incidents")
```

- `revision` is this migration's ID. `down_revision` is the one before it. `None` means this is the first. The chain of these IDs gives the order.
- `upgrade` applies the change. `downgrade` reverses it.
- `server_default` makes the database fill in the value, so rows inserted by any client get it.

### How Alembic finds the database

[app/migrations/env.py](../../app/migrations/env.py) imports `database_url` from the application, so the migration and the API always use the same connection settings:

```python
from app.db import Base, database_url
```

That import is what failed on the first deploy. The `alembic` command does not add the current directory to Python's search path, so `app` could not be found. The fix is one line in [app/alembic.ini](../../app/alembic.ini):

```ini
[alembic]
script_location = migrations
prepend_sys_path = .
```

![The failure and fix](../screenshots/11-debug-migration.png)

### When the migration runs

As a Helm `pre-install,pre-upgrade` hook (Chapter 8). The sequence on every deploy is: migrate, then roll out new pods.

### Readiness depends on the database

From Chapter 3: `/readyz` runs `SELECT 1`. If the database is unreachable, pods are marked not ready and receive no traffic.

## See it yourself

Full command list: section 4 of [TESTING.md](../TESTING.md). The essentials:

```bash
kubectl apply -f k8s/psql-client.yaml
```

```bash
kubectl -n app exec -it psql -- psql
```

At the prompt, try `\dt`, `\d incidents`, `select * from incidents;`, `\q`.

The schema that the migration created:

![Schema](../screenshots/13-database-schema.png)

Compare the `\d incidents` output with the migration code above, column by column. They match because the migration created exactly that.

The data and the connection pools:

![Data](../screenshots/14-database-data.png)

In the third query, each `client_addr` is one API pod's IP, and each holds 5 idle connections. That is the pool described above.

Encryption and exposure:

![RDS settings](../screenshots/15-database-rds.png)

`SSL Protocol TLSv1.3` is encryption in transit. `Encrypted True` is encryption at rest. `Public False` and `Superuser off` complete the picture.

Clean up:

```bash
kubectl delete -f k8s/psql-client.yaml
```

### Exercise: add a column

This is the best way to learn migrations.

1. Add `assignee: Mapped[str] = mapped_column(String(100), default="")` to the `Incident` class.
2. Create `app/migrations/versions/0002_add_assignee.py` with `revision = "0002"`, `down_revision = "0001"`, and an `upgrade` that calls `op.add_column("incidents", sa.Column("assignee", sa.String(100), nullable=False, server_default=""))`.
3. Add `assignee` to `IncidentOut`.
4. Run `scripts/up.sh -y --skip-ansible`.
5. Check with `\d incidents` and `select * from alembic_version;` (expect `0002`).

## Common mistakes

- **Migrations that break running code.** During a rollout, old pods and new pods run together against the new schema. Dropping or renaming a column the old code still reads causes errors. The safe pattern is **expand then contract**: first add the new column (old code ignores it), deploy code that uses it, and remove the old column in a later release.
- **Assuming rollback reverses the schema.** `helm rollback` does not run `downgrade`.
- **Pool size times pods exceeds the connection limit.** New pods fail to connect at exactly the moment you scale up.
- **Editing a migration that has already run.** Alembic will not rerun it. Write a new migration.
- **Opening the database to the internet to "have a look".** Use the psql pod.
- **No backups, with data that matters.** The settings here suit only disposable data.

## Beyond this project

- **Backups and point-in-time recovery.** RDS can restore to any second within the retention window.
- **Multi-AZ and failover.** A synchronous standby in another AZ. Failover takes about a minute and the hostname stays the same.
- **Read replicas.** Copies that serve read queries to take load off the primary.
- **Secrets Manager with rotation.** RDS can store the master password in Secrets Manager and rotate it automatically (`manage_master_user_password = true`). The External Secrets Operator can then sync it into Kubernetes.
- **IAM database authentication.** Connect with a short-lived IAM token instead of a password.
- **RDS Proxy and PgBouncer.** Connection poolers between app and database that let many pods share few connections.
- **Indexes and `EXPLAIN`.** `explain analyze select ...` shows how a query runs. Adding an index on a column you filter by, such as `status`, is the most common performance fix.
- **Aurora.** AWS's own PostgreSQL-compatible engine with faster failover. Not available on the Free plan.
- **Parameter groups.** Server settings such as `max_connections`.
- **Performance Insights and slow query logs.** Tools for finding expensive queries.
- **Autogenerated migrations.** `alembic revision --autogenerate` compares models to the database and drafts a migration. Always review the result.

## Check yourself

1. Why must the application be stateless, and where does state live?
2. What does `alembic upgrade head` do, and how does it know what has already run?
3. Why should the app not create tables at startup?
4. With 4 pods and the default pool, how many connections may be open? Why does that matter?
5. Name three RDS settings in this project that you would change for production.
6. What is the expand-then-contract pattern and what failure does it prevent?
7. Why can you not connect to the database from your laptop, and how do you connect instead?

## References

- Amazon RDS user guide: https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Welcome.html
- RDS best practices: https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/CHAP_BestPractices.html
- PostgreSQL tutorial: https://www.postgresql.org/docs/current/tutorial.html
- psql reference: https://www.postgresql.org/docs/current/app-psql.html
- Alembic tutorial: https://alembic.sqlalchemy.org/en/latest/tutorial.html
- SQLAlchemy connection pooling: https://docs.sqlalchemy.org/en/20/core/pooling.html
- AWS Secrets Manager: https://docs.aws.amazon.com/secretsmanager/latest/userguide/intro.html
