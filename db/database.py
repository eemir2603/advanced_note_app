"""
Database connection management.

WHY a dedicated Database class instead of just calling sqlite3.connect()
everywhere:
- Every repository needs the exact same setup: foreign keys turned on,
  row_factory set so queries return dict-like rows instead of raw tuples,
  and the schema applied on first run. Centralizing this means every
  repository trusts that "the connection I get is already configured
  correctly" instead of repeating that setup five times.
- Tests need a completely separate, throwaway database (usually
  ":memory:") so they never touch your real notes. Passing db_path as a
  constructor argument makes that trivial - see tests/conftest.py later.

WHY sqlite3.Row instead of plain tuples:
row["title"] is far more readable and less fragile than row[1] - if we
ever reorder columns in schema.sql, tuple-index code silently breaks while
name-based access keeps working.
"""

import sqlite3
from pathlib import Path

import config

SCHEMA_PATH = Path(__file__).parent / "schema.sql"


class Database:
    def __init__(self, db_path: Path | str = None):
        # Default to the real app database, but allow tests/other callers
        # to point at ":memory:" or a temp file instead.
        self.db_path = str(db_path) if db_path is not None else str(config.DATABASE_PATH)
        self._connection: sqlite3.Connection | None = None

    def connect(self) -> sqlite3.Connection:
        """Open the connection (idempotent) and make sure the schema exists."""
        if self._connection is None:
            # If we're pointing at a real file (not :memory:), make sure
            # its parent folder exists first - sqlite3 won't create
            # directories for us.
            if self.db_path != ":memory:":
                Path(self.db_path).parent.mkdir(parents=True, exist_ok=True)

            self._connection = sqlite3.connect(self.db_path)
            self._connection.row_factory = sqlite3.Row
            self._connection.execute("PRAGMA foreign_keys = ON")
            self._apply_schema()
        return self._connection

    def _apply_schema(self) -> None:
        """Run schema.sql. Every statement uses IF NOT EXISTS, so this is
        safe to call on every app startup - it only creates what's missing,
        never touches existing data. This is our (very simple) migration
        strategy for now; a real migration/versioning system can replace
        this later if the schema needs to evolve non-additively."""
        schema_sql = SCHEMA_PATH.read_text()
        self._connection.executescript(schema_sql)
        self._connection.commit()

    def close(self) -> None:
        if self._connection is not None:
            self._connection.close()
            self._connection = None

    def __enter__(self) -> sqlite3.Connection:
        return self.connect()

    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        # Deliberately do NOT close the connection here - a single Database
        # instance is meant to be reused for the app's whole lifetime
        # (repositories share one connection). __enter__/__exit__ just lets
        # call sites use `with db as conn:` for readability if they want.
        pass
