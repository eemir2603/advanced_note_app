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

from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.reminder_manager import ReminderManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.checklist_repository import ChecklistRepository
from db.repositories.folder_repository import FolderRepository
from db.repositories.note_repository import NoteRepository
from db.repositories.reminder_repository import ReminderRepository
from db.repositories.tag_repository import TagRepository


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


@pytest.fixture
def folder_manager(db_connection):
    return FolderManager(FolderRepository(db_connection))


@pytest.fixture
def tag_manager(db_connection):
    return TagManager(TagRepository(db_connection))


@pytest.fixture
def checklist_manager(db_connection):
    return ChecklistManager(ChecklistRepository(db_connection))


@pytest.fixture
def reminder_manager(db_connection):
    return ReminderManager(ReminderRepository(db_connection))

