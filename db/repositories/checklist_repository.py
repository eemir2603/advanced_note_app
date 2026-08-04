"""
ChecklistRepository — raw persistence for the `checklist_items` table.

WHY position exists and how it's maintained:
Items need a stable display order the user controls (drag to reorder
later). We keep it simple for now: new items get appended at the end
(max(position) + 1), and reordering support can be added later without a
schema change since the column already exists.
"""

import sqlite3

from core.models import ChecklistItem


class ChecklistRepository:
    def __init__(self, connection: sqlite3.Connection):
        self._conn = connection

    def add(self, item: ChecklistItem) -> ChecklistItem:
        if item.position == 0:
            # Auto-append to the end unless the caller explicitly set a
            # position (e.g. during reordering).
            row = self._conn.execute(
                "SELECT COALESCE(MAX(position), -1) + 1 AS next_pos FROM checklist_items WHERE note_id = ?",
                (item.note_id,),
            ).fetchone()
            item.position = row["next_pos"]

        cursor = self._conn.execute(
            "INSERT INTO checklist_items (note_id, text, is_checked, position) VALUES (?, ?, ?, ?)",
            (item.note_id, item.text, int(item.is_checked), item.position),
        )
        self._conn.commit()
        item.id = cursor.lastrowid
        return item

    def get_by_id(self, item_id: int) -> ChecklistItem | None:
        row = self._conn.execute(
            "SELECT * FROM checklist_items WHERE id = ?", (item_id,)
        ).fetchone()
        return self._row_to_item(row) if row else None

    def list_by_note(self, note_id: int) -> list[ChecklistItem]:
        rows = self._conn.execute(
            "SELECT * FROM checklist_items WHERE note_id = ? ORDER BY position",
            (note_id,),
        ).fetchall()
        return [self._row_to_item(row) for row in rows]

    def update(self, item: ChecklistItem) -> ChecklistItem:
        if item.id is None:
            raise ValueError("Cannot update a checklist item that has no id")
        self._conn.execute(
            "UPDATE checklist_items SET text = ?, is_checked = ?, position = ? WHERE id = ?",
            (item.text, int(item.is_checked), item.position, item.id),
        )
        self._conn.commit()
        return item

    def delete(self, item_id: int) -> None:
        self._conn.execute("DELETE FROM checklist_items WHERE id = ?", (item_id,))
        self._conn.commit()

    @staticmethod
    def _row_to_item(row: sqlite3.Row) -> ChecklistItem:
        return ChecklistItem(
            id=row["id"],
            note_id=row["note_id"],
            text=row["text"],
            is_checked=bool(row["is_checked"]),
            position=row["position"],
        )

