"""
TagRepository — raw persistence for `tags` and the `note_tags` join table.

WHY the note<->tag linking methods live here (not in NoteRepository):
Tags own the concept of "which notes have this tag" just as much as notes
own "which tags does this note have." Since it's a many-to-many
relationship, it has to live somewhere - we chose TagRepository since
tag management (create/rename/delete tags, list a note's tags) is the
more natural home for it. NoteRepository stays focused on the notes table.
"""

import sqlite3

from core.models import Tag


class TagRepository:
    def __init__(self, connection: sqlite3.Connection):
        self._conn = connection

    def add(self, tag: Tag) -> Tag:
        cursor = self._conn.execute(
            "INSERT INTO tags (name, color) VALUES (?, ?)", (tag.name, tag.color)
        )
        self._conn.commit()
        tag.id = cursor.lastrowid
        return tag

    def get_by_id(self, tag_id: int) -> Tag | None:
        row = self._conn.execute("SELECT * FROM tags WHERE id = ?", (tag_id,)).fetchone()
        return self._row_to_tag(row) if row else None

    def get_by_name(self, name: str) -> Tag | None:
        row = self._conn.execute("SELECT * FROM tags WHERE name = ?", (name,)).fetchone()
        return self._row_to_tag(row) if row else None

    def list_all(self) -> list[Tag]:
        rows = self._conn.execute("SELECT * FROM tags ORDER BY name").fetchall()
        return [self._row_to_tag(row) for row in rows]

    def delete(self, tag_id: int) -> None:
        # note_tags rows referencing this tag are removed automatically via
        # ON DELETE CASCADE in schema.sql.
        self._conn.execute("DELETE FROM tags WHERE id = ?", (tag_id,))
        self._conn.commit()

    # --- note <-> tag linking --------------------------------------------

    def link_note_to_tag(self, note_id: int, tag_id: int) -> None:
        # INSERT OR IGNORE: linking the same note+tag twice should be a
        # harmless no-op, not a crash - the (note_id, tag_id) primary key
        # already prevents duplicates at the DB level.
        self._conn.execute(
            "INSERT OR IGNORE INTO note_tags (note_id, tag_id) VALUES (?, ?)",
            (note_id, tag_id),
        )
        self._conn.commit()

    def unlink_note_from_tag(self, note_id: int, tag_id: int) -> None:
        self._conn.execute(
            "DELETE FROM note_tags WHERE note_id = ? AND tag_id = ?", (note_id, tag_id)
        )
        self._conn.commit()

    def get_tags_for_note(self, note_id: int) -> list[Tag]:
        rows = self._conn.execute(
            """
            SELECT tags.* FROM tags
            JOIN note_tags ON tags.id = note_tags.tag_id
            WHERE note_tags.note_id = ?
            ORDER BY tags.name
            """,
            (note_id,),
        ).fetchall()
        return [self._row_to_tag(row) for row in rows]

    def get_note_ids_for_tag(self, tag_id: int) -> list[int]:
        rows = self._conn.execute(
            "SELECT note_id FROM note_tags WHERE tag_id = ?", (tag_id,)
        ).fetchall()
        return [row["note_id"] for row in rows]

    @staticmethod
    def _row_to_tag(row: sqlite3.Row) -> Tag:
        return Tag(id=row["id"], name=row["name"], color=row["color"])

