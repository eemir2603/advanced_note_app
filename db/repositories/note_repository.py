"""
NoteRepository — the ONLY place in the app that writes raw SQL for notes.

WHY this boundary matters:
If tomorrow you want to switch from SQLite to PostgreSQL, or add caching,
or log every query, you touch this ONE file. core/note_manager.py (Step 3)
will call these methods without knowing or caring that SQLite exists
underneath. That's the entire point of the repository pattern.

WHY every method takes/returns core.models.Note, never sqlite3.Row:
Rows are a SQLite implementation detail. The moment a Row escapes this
file, every caller becomes coupled to sqlite3's API. We convert at the
boundary (see _row_to_note) so nothing outside db/ ever sees a Row.
"""

import sqlite3
from datetime import datetime

from core.models import Note


class NoteRepository:
    def __init__(self, connection: sqlite3.Connection):
        self._conn = connection

    def add(self, note: Note) -> Note:
        """Insert a new note and return it with its assigned id."""
        now = datetime.now().isoformat()
        cursor = self._conn.execute(
            """
            INSERT INTO notes (title, content, folder_id, is_pinned,
                                is_encrypted, note_type, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                note.title,
                note.content,
                note.folder_id,
                int(note.is_pinned),
                int(note.is_encrypted),
                note.note_type,
                now,
                now,
            ),
        )
        self._conn.commit()
        note.id = cursor.lastrowid
        note.created_at = datetime.fromisoformat(now)
        note.updated_at = datetime.fromisoformat(now)
        return note

    def get_by_id(self, note_id: int) -> Note | None:
        row = self._conn.execute(
            "SELECT * FROM notes WHERE id = ?", (note_id,)
        ).fetchone()
        return self._row_to_note(row) if row else None

    def list_all(self) -> list[Note]:
        rows = self._conn.execute(
            "SELECT * FROM notes ORDER BY is_pinned DESC, updated_at DESC"
        ).fetchall()
        return [self._row_to_note(row) for row in rows]

    def list_by_folder(self, folder_id: int | None) -> list[Note]:
        """folder_id=None returns notes that aren't filed in any folder
        (folder_id IS NULL in the DB), not "all notes" - use list_all() for
        that. This mirrors how the UI will treat an "Unfiled" pseudo-folder."""
        rows = self._conn.execute(
            """
            SELECT * FROM notes
            WHERE folder_id IS ?
            ORDER BY is_pinned DESC, updated_at DESC
            """,
            (folder_id,),
        ).fetchall()
        return [self._row_to_note(row) for row in rows]

    def search(self, query: str) -> list[Note]:
        """Full-text search over title+content using the notes_fts index
        built in schema.sql. WHY FTS5 instead of `LIKE '%query%'`: LIKE
        can't use an index for a leading wildcard, so it gets slower as
        note count grows (a full table scan every keystroke). FTS5 is
        purpose-built for this and stays fast at any scale. It also gives
        us free ranking/relevance ordering via `ORDER BY rank`."""
        query = query.strip()
        if not query:
            return []

        fts_query = self._build_fts_query(query)
        rows = self._conn.execute(
            """
            SELECT notes.* FROM notes
            JOIN notes_fts ON notes.id = notes_fts.rowid
            WHERE notes_fts MATCH ?
            ORDER BY rank
            """,
            (fts_query,),
        ).fetchall()
        return [self._row_to_note(row) for row in rows]

    @staticmethod
    def _build_fts_query(raw_query: str) -> str:
        """Turns free-typed user text into a safe FTS5 MATCH expression.

        WHY this exists: FTS5's query syntax treats characters like " * -
        ^ as operators. If a user searches for `#school` or a note with a
        stray quote, passing that straight to MATCH would raise a syntax
        error instead of just... searching. We wrap every word in double
        quotes (making it a literal phrase token to FTS5, stripping its
        special meaning) and append * for prefix matching, so typing
        "band" starts matching "bandit" before the word is finished -
        this is what makes live search-as-you-type feel responsive.
        """
        words = raw_query.replace('"', ' ').split()
        return " ".join(f'"{word}"*' for word in words)

    def update(self, note: Note) -> Note:
        if note.id is None:
            raise ValueError("Cannot update a note that has no id (use add() instead)")
        now = datetime.now().isoformat()
        self._conn.execute(
            """
            UPDATE notes
            SET title = ?, content = ?, folder_id = ?, is_pinned = ?,
                is_encrypted = ?, note_type = ?, updated_at = ?
            WHERE id = ?
            """,
            (
                note.title,
                note.content,
                note.folder_id,
                int(note.is_pinned),
                int(note.is_encrypted),
                note.note_type,
                now,
                note.id,
            ),
        )
        self._conn.commit()
        note.updated_at = datetime.fromisoformat(now)
        return note

    def delete(self, note_id: int) -> None:
        self._conn.execute("DELETE FROM notes WHERE id = ?", (note_id,))
        self._conn.commit()

    @staticmethod
    def _row_to_note(row: sqlite3.Row) -> Note:
        return Note(
            id=row["id"],
            title=row["title"],
            content=row["content"],
            folder_id=row["folder_id"],
            is_pinned=bool(row["is_pinned"]),
            is_encrypted=bool(row["is_encrypted"]),
            note_type=row["note_type"],
            created_at=datetime.fromisoformat(row["created_at"]),
            updated_at=datetime.fromisoformat(row["updated_at"]),
        )

