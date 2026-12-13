from alembic import context
from sqlalchemy import create_engine

from app.db import Base, database_url

target_metadata = Base.metadata


def run_migrations() -> None:
    engine = create_engine(database_url())
    with engine.connect() as connection:
        context.configure(connection=connection, target_metadata=target_metadata)
        with context.begin_transaction():
            context.run_migrations()


run_migrations()
