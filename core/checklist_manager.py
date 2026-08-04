"""
ChecklistManager — business rules for checklist items.

WHY toggle_item/update_item_text only take an item_id (not the full item):
Ticking a checkbox is the single most frequent action on a checklist -
it should be a one-argument call ("toggle this item"), not require the
caller to reconstruct the whole ChecklistItem object. Same philosophy as
NoteManager.toggle_pin().
"""

from core.models import ChecklistItem
from db.repositories.checklist_repository import ChecklistRepository


class ChecklistManager:
    def __init__(self, checklist_repository: ChecklistRepository):
        self._repo = checklist_repository

    def add_item(self, note_id: int, text: str) -> ChecklistItem:
        text = text.strip()
        if not text:
            raise ValueError("Checklist item text cannot be empty")
        return self._repo.add(ChecklistItem(id=None, note_id=note_id, text=text))

    def list_items(self, note_id: int) -> list[ChecklistItem]:
        return self._repo.list_by_note(note_id)

    def toggle_item(self, item_id: int) -> ChecklistItem:
        item = self._get_or_raise(item_id)
        item.is_checked = not item.is_checked
        return self._repo.update(item)

    def update_item_text(self, item_id: int, new_text: str) -> ChecklistItem:
        new_text = new_text.strip()
        if not new_text:
            raise ValueError("Checklist item text cannot be empty")
        item = self._get_or_raise(item_id)
        item.text = new_text
        return self._repo.update(item)

    def delete_item(self, item_id: int) -> None:
        self._repo.delete(item_id)

    def _get_or_raise(self, item_id: int) -> ChecklistItem:
        item = self._repo.get_by_id(item_id)
        if item is None:
            raise ValueError(f"No checklist item with id={item_id}")
        return item

