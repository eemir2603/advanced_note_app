import pytest


def test_get_or_create_tag_creates_new_tag(tag_manager):
    tag = tag_manager.get_or_create_tag("#school")
    assert tag.id is not None
    assert tag.name == "school"  # leading # stripped, lowercased


def test_get_or_create_tag_reuses_existing_tag(tag_manager):
    first = tag_manager.get_or_create_tag("project")
    second = tag_manager.get_or_create_tag("Project")  # different case

    assert first.id == second.id


def test_set_tags_for_note_links_and_unlinks(tag_manager, note_manager):
    note = note_manager.create_note(title="Bandit notes")

    tag_manager.set_tags_for_note(note.id, ["school", "ctf"])
    assert {t.name for t in tag_manager.tags_for_note(note.id)} == {"school", "ctf"}

    # Replacing with a different set should drop "school", keep "ctf", add "linux"
    tag_manager.set_tags_for_note(note.id, ["ctf", "linux"])
    assert {t.name for t in tag_manager.tags_for_note(note.id)} == {"ctf", "linux"}


def test_note_ids_for_tag(tag_manager, note_manager):
    note1 = note_manager.create_note(title="Note 1")
    note2 = note_manager.create_note(title="Note 2")
    tag = tag_manager.get_or_create_tag("shared")

    tag_manager.set_tags_for_note(note1.id, ["shared"])
    tag_manager.set_tags_for_note(note2.id, ["shared"])

    note_ids = tag_manager.note_ids_for_tag(tag.id)
    assert set(note_ids) == {note1.id, note2.id}

