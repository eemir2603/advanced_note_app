"""
Shared pytest fixtures.

WHY ":memory:" for tests:
Tests must never touch the real ~/.local/share/NoteForge/noteforge.db -
that would (a) pollute your actual notes and (b) make tests depend on
whatever state your real database happens to be in, breaking repeatability.
An in-memory SQLite database is created fresh for every single test
function and vanishes the moment the connection closes.
"""

import pytest

from core.note_manager import NoteManager
from db.database import Database
from db.repositories.note_repository import NoteRepository


@pytest.fixture
def db_connection():
    database = Database(db_path=":memory:")
    conn = database.connect()
    yield conn
    database.close()


@pytest.fixture
def note_manager(db_connection):
    """A NoteManager wired to a fresh in-memory database. Any test that
    needs to exercise business rules (validation, pinning, etc.) should
    use this instead of talking to NoteRepository directly."""
    return NoteManager(NoteRepository(db_connection))
