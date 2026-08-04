"""
FolderRepository — raw persistence for the `folders` table.

Same pattern as NoteRepository: only place that touches SQL for folders,
converts sqlite3.Row <-> core.models.Folder at the boundary.
"""

import sqlite3
from datetime import datetime

from core.models import Folder


class FolderRepository:
    def __init__(self, connection: sqlite3.Connection):
        self._conn = connection

    def add(self, folder: Folder) -> Folder:
        now = datetime.now().isoformat()
        cursor = self._conn.execute(
            "INSERT INTO folders (name, parent_id, created_at) VALUES (?, ?, ?)",
            (folder.name, folder.parent_id, now),
        )
        self._conn.commit()
        folder.id = cursor.lastrowid
        folder.created_at = datetime.fromisoformat(now)
        return folder

    def get_by_id(self, folder_id: int) -> Folder | None:
        row = self._conn.execute(
            "SELECT * FROM folders WHERE id = ?", (folder_id,)
        ).fetchone()
        return self._row_to_folder(row) if row else None

    def list_all(self) -> list[Folder]:
        rows = self._conn.execute("SELECT * FROM folders ORDER BY name").fetchall()
        return [self._row_to_folder(row) for row in rows]

    def update(self, folder: Folder) -> Folder:
        if folder.id is None:
            raise ValueError("Cannot update a folder that has no id (use add() instead)")
        self._conn.execute(
            "UPDATE folders SET name = ?, parent_id = ? WHERE id = ?",
            (folder.name, folder.parent_id, folder.id),
        )
        self._conn.commit()
        return folder

    def delete(self, folder_id: int) -> None:
        # Notes in this folder aren't deleted - schema.sql sets their
        # folder_id to NULL (ON DELETE SET NULL), so deleting a folder
        # never destroys the notes inside it, just "unfiles" them.
        self._conn.execute("DELETE FROM folders WHERE id = ?", (folder_id,))
        self._conn.commit()

    @staticmethod
    def _row_to_folder(row: sqlite3.Row) -> Folder:
        return Folder(
            id=row["id"],
            name=row["name"],
            parent_id=row["parent_id"],
            created_at=datetime.fromisoformat(row["created_at"]),
        )

