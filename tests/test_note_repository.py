"""
Tests for NoteRepository.

WHY we test the repository directly (not through the UI):
This is the payoff of the layered architecture from the doc - we can prove
"notes are actually saved and retrieved correctly" in milliseconds, with
zero Qt windows, zero clicking. If this breaks, we know instantly, before
it ever reaches a human clicking around the app.
"""

from core.models import Note
from db.repositories.note_repository import NoteRepository


def test_add_note_assigns_id(db_connection):
    repo = NoteRepository(db_connection)
    note = Note(id=None, title="First note", content="Hello world")

    saved = repo.add(note)

    assert saved.id is not None
    assert saved.title == "First note"


def test_get_by_id_returns_saved_note(db_connection):
    repo = NoteRepository(db_connection)
    saved = repo.add(Note(id=None, title="Bandit notes", content="level 0 -> ssh"))

    fetched = repo.get_by_id(saved.id)

    assert fetched is not None
    assert fetched.title == "Bandit notes"
    assert fetched.content == "level 0 -> ssh"


def test_get_by_id_returns_none_for_missing_note(db_connection):
    repo = NoteRepository(db_connection)

    assert repo.get_by_id(9999) is None


def test_list_all_returns_pinned_notes_first(db_connection):
    repo = NoteRepository(db_connection)
    repo.add(Note(id=None, title="Normal note"))
    repo.add(Note(id=None, title="Pinned note", is_pinned=True))

    notes = repo.list_all()

    assert notes[0].title == "Pinned note"
    assert notes[0].is_pinned is True


def test_update_changes_title_and_content(db_connection):
    repo = NoteRepository(db_connection)
    saved = repo.add(Note(id=None, title="Old title", content="Old content"))

    saved.title = "New title"
    saved.content = "New content"
    repo.update(saved)

    fetched = repo.get_by_id(saved.id)
    assert fetched.title == "New title"
    assert fetched.content == "New content"


def test_delete_removes_note(db_connection):
    repo = NoteRepository(db_connection)
    saved = repo.add(Note(id=None, title="Temporary note"))

    repo.delete(saved.id)

    assert repo.get_by_id(saved.id) is None
