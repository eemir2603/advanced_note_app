import pytest


def test_add_item_succeeds(checklist_manager, note_manager):
    note = note_manager.create_note(title="Groceries", note_type="checklist")

    item = checklist_manager.add_item(note.id, "Buy milk")

    assert item.id is not None
    assert item.text == "Buy milk"
    assert item.is_checked is False


def test_add_item_rejects_empty_text(checklist_manager, note_manager):
    note = note_manager.create_note(title="Groceries", note_type="checklist")
    with pytest.raises(ValueError):
        checklist_manager.add_item(note.id, "   ")


def test_items_are_ordered_by_position(checklist_manager, note_manager):
    note = note_manager.create_note(title="Groceries", note_type="checklist")
    checklist_manager.add_item(note.id, "First")
    checklist_manager.add_item(note.id, "Second")
    checklist_manager.add_item(note.id, "Third")

    items = checklist_manager.list_items(note.id)

    assert [i.text for i in items] == ["First", "Second", "Third"]


def test_toggle_item_flips_checked_state(checklist_manager, note_manager):
    note = note_manager.create_note(title="Groceries", note_type="checklist")
    item = checklist_manager.add_item(note.id, "Buy milk")
    assert item.is_checked is False

    toggled = checklist_manager.toggle_item(item.id)
    assert toggled.is_checked is True

    toggled_again = checklist_manager.toggle_item(item.id)
    assert toggled_again.is_checked is False


def test_update_item_text(checklist_manager, note_manager):
    note = note_manager.create_note(title="Groceries", note_type="checklist")
    item = checklist_manager.add_item(note.id, "Buy milk")

    updated = checklist_manager.update_item_text(item.id, "Buy oat milk")

    assert updated.text == "Buy oat milk"


def test_delete_item(checklist_manager, note_manager):
    note = note_manager.create_note(title="Groceries", note_type="checklist")
    item = checklist_manager.add_item(note.id, "Buy milk")

    checklist_manager.delete_item(item.id)

    assert checklist_manager.list_items(note.id) == []


def test_toggle_nonexistent_item_raises(checklist_manager):
    with pytest.raises(ValueError):
        checklist_manager.toggle_item(9999)

