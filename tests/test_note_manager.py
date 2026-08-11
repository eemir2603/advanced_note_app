"""
Tests for NoteManager - focused on business RULES, not persistence
(persistence is already covered in test_note_repository.py). These tests
answer "does the manager enforce the rules it's supposed to?", e.g. can
you create a note with an empty title (you shouldn't be able to).
"""

import pytest

from core.models import Note


def test_create_note_succeeds_with_valid_title(note_manager):
    note = note_manager.create_note(title="Bandit level 6", content="find / -user...")

    assert note.id is not None
    assert note.title == "Bandit level 6"


def test_create_note_rejects_empty_title(note_manager):
    with pytest.raises(ValueError):
        note_manager.create_note(title="")


def test_create_note_rejects_whitespace_only_title(note_manager):
    with pytest.raises(ValueError):
        note_manager.create_note(title="   ")


def test_create_note_strips_surrounding_whitespace(note_manager):
    note = note_manager.create_note(title="  Trimmed title  ")

    assert note.title == "Trimmed title"


def test_update_note_content_changes_only_given_fields(note_manager):
    note = note_manager.create_note(title="Original", content="Original content")

    updated = note_manager.update_note_content(note.id, content="New content")

    assert updated.title == "Original"        # untouched
    assert updated.content == "New content"    # changed


def test_update_note_content_rejects_empty_title(note_manager):
    note = note_manager.create_note(title="Original")

    with pytest.raises(ValueError):
        note_manager.update_note_content(note.id, title="   ")


def test_update_nonexistent_note_raises(note_manager):
    with pytest.raises(ValueError):
        note_manager.update_note_content(9999, title="Doesn't matter")


def test_toggle_pin_flips_state(note_manager):
    note = note_manager.create_note(title="Important note")
    assert note.is_pinned is False

    pinned = note_manager.toggle_pin(note.id)
    assert pinned.is_pinned is True

    unpinned = note_manager.toggle_pin(note.id)
    assert unpinned.is_pinned is False


def test_delete_note_removes_it(note_manager):
    note = note_manager.create_note(title="Temporary")

    note_manager.delete_note(note.id)

    assert note_manager.get_note(note.id) is None


def test_create_note_can_be_marked_encrypted(note_manager):
    note = note_manager.create_note(title="Secret", content="ciphertext-blob", is_encrypted=True)

    assert note.is_encrypted is True
    assert note_manager.get_note(note.id).is_encrypted is True


def test_set_encrypted_flips_flag(note_manager):
    note = note_manager.create_note(title="Some note")
    assert note.is_encrypted is False

    encrypted = note_manager.set_encrypted(note.id, True)
    assert encrypted.is_encrypted is True

    decrypted = note_manager.set_encrypted(note.id, False)
    assert decrypted.is_encrypted is False

