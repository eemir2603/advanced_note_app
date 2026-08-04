#!/bin/bash
# Run this from inside your advanced_note_app repo folder:
#   bash apply_step5.sh
set -e

echo "Creating core/folder_manager.py..."
cat > core/folder_manager.py << 'EOF'
"""
FolderManager — business rules for folders.

Mirrors NoteManager's shape: thin validation wrapper around
FolderRepository. Kept deliberately simple for v1 (flat folders, per the
architecture decision) - nesting support already exists in the schema via
parent_id if we want to turn it on later, without a migration.
"""

from core.models import Folder
from db.repositories.folder_repository import FolderRepository


class FolderManager:
    def __init__(self, folder_repository: FolderRepository):
        self._repo = folder_repository

    def create_folder(self, name: str) -> Folder:
        name = name.strip()
        if not name:
            raise ValueError("Folder name cannot be empty")
        return self._repo.add(Folder(id=None, name=name))

    def rename_folder(self, folder_id: int, new_name: str) -> Folder:
        new_name = new_name.strip()
        if not new_name:
            raise ValueError("Folder name cannot be empty")
        folder = self._repo.get_by_id(folder_id)
        if folder is None:
            raise ValueError(f"No folder with id={folder_id}")
        folder.name = new_name
        return self._repo.update(folder)

    def delete_folder(self, folder_id: int) -> None:
        self._repo.delete(folder_id)

    def list_folders(self) -> list[Folder]:
        return self._repo.list_all()

EOF

echo "Creating core/tag_manager.py..."
cat > core/tag_manager.py << 'EOF'
"""
TagManager — business rules for tags and note<->tag linking.

WHY get_or_create_tag exists (rather than making the caller check first):
The natural user flow is typing "#school" while editing a note - the user
doesn't care or know whether that tag already exists in the DB. Handling
"find it, or create it if it's new" as one atomic operation here means the
UI layer never needs an if/else for that.

WHY set_tags_for_note replaces the whole tag set instead of add/remove
one at a time:
The UI (Step 5's tag selector) will let the user pick tags from a
multi-select list and hit save - it naturally produces "here's the full
new list of tags for this note," not a sequence of individual add/remove
calls. Diffing old vs new here means the UI doesn't need to track what
changed itself.
"""

from core.models import Tag
from db.repositories.tag_repository import TagRepository


class TagManager:
    def __init__(self, tag_repository: TagRepository):
        self._repo = tag_repository

    def get_or_create_tag(self, name: str) -> Tag:
        name = self._normalize(name)
        if not name:
            raise ValueError("Tag name cannot be empty")

        existing = self._repo.get_by_name(name)
        if existing is not None:
            return existing
        return self._repo.add(Tag(id=None, name=name))

    def list_all_tags(self) -> list[Tag]:
        return self._repo.list_all()

    def tags_for_note(self, note_id: int) -> list[Tag]:
        return self._repo.get_tags_for_note(note_id)

    def set_tags_for_note(self, note_id: int, tag_names: list[str]) -> list[Tag]:
        """Replace this note's tags with exactly the given set of names,
        creating any tags that don't exist yet."""
        desired_tags = [self.get_or_create_tag(name) for name in tag_names]
        desired_ids = {tag.id for tag in desired_tags}

        current_tags = self._repo.get_tags_for_note(note_id)
        current_ids = {tag.id for tag in current_tags}

        for tag_id in current_ids - desired_ids:
            self._repo.unlink_note_from_tag(note_id, tag_id)
        for tag_id in desired_ids - current_ids:
            self._repo.link_note_to_tag(note_id, tag_id)

        return desired_tags

    def delete_tag(self, tag_id: int) -> None:
        self._repo.delete(tag_id)

    def note_ids_for_tag(self, tag_id: int) -> list[int]:
        return self._repo.get_note_ids_for_tag(tag_id)

    @staticmethod
    def _normalize(name: str) -> str:
        # Tags are conventionally typed as "#school" but stored without
        # the leading "#" - the UI adds it back for display. Also
        # lowercased so "#School" and "#school" are the same tag.
        return name.strip().lstrip("#").lower()

EOF

echo "Creating db/repositories/folder_repository.py..."
cat > db/repositories/folder_repository.py << 'EOF'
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

EOF

echo "Creating db/repositories/tag_repository.py..."
cat > db/repositories/tag_repository.py << 'EOF'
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

EOF

echo "Creating ui/widgets/sidebar.py..."
cat > ui/widgets/sidebar.py << 'EOF'
"""
SidebarWidget — folder list + tag list on the far left of the window.

WHY folder selection uses a sentinel value instead of always being an int:
There are three distinct things the user can click: "All Notes" (no filter
at all), "Unfiled" (notes with folder_id IS NULL), or a specific folder.
The first two aren't real folders in the database, so they can't be
represented by a real folder id. We use the string "all" as a sentinel for
"All Notes" and Python's None for "Unfiled" (which conveniently matches
what NoteRepository.list_by_folder(None) already expects - no translation
needed at the call site).

WHY folders and tags are two separate QListWidgets instead of one tree:
Folders are single-select (a note lives in exactly one folder or none).
Tags act as an independent filter on top of that (multiple tags could
apply to one note). Mixing them into one tree would blur that distinction
visually and in the click-handling code.
"""

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QAbstractItemView,
    QInputDialog,
    QLabel,
    QListWidget,
    QListWidgetItem,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from core.models import Folder, Tag

ALL_NOTES = "all"  # sentinel: folder_selected emits this for "show everything"


class SidebarWidget(QWidget):
    folder_selected = Signal(object)   # ALL_NOTES | None (unfiled) | int (folder id)
    tag_selected = Signal(object)      # None (clear filter) | int (tag id)
    new_folder_requested = Signal(str)

    def __init__(self):
        super().__init__()

        self.new_folder_button = QPushButton("+ New Folder")

        self.folder_list = QListWidget()
        self.folder_list.setSelectionMode(QAbstractItemView.SingleSelection)

        self.tag_list = QListWidget()
        self.tag_list.setSelectionMode(QAbstractItemView.SingleSelection)

        layout = QVBoxLayout(self)
        layout.addWidget(QLabel("Folders"))
        layout.addWidget(self.new_folder_button)
        layout.addWidget(self.folder_list, stretch=1)
        layout.addWidget(QLabel("Tags"))
        layout.addWidget(self.tag_list, stretch=1)

        self.new_folder_button.clicked.connect(self._on_new_folder_clicked)
        self.folder_list.currentItemChanged.connect(self._on_folder_changed)
        self.tag_list.currentItemChanged.connect(self._on_tag_changed)

    def refresh_folders(self, folders: list[Folder]) -> None:
        """Rebuilds the folder list: All Notes, Unfiled, then every real
        folder. Called after any folder add/delete/rename so the sidebar
        never shows stale data."""
        self.folder_list.blockSignals(True)  # avoid firing folder_selected
        self.folder_list.clear()             # while we're rebuilding, not
                                              # reacting to a real user click

        all_item = QListWidgetItem("All Notes")
        all_item.setData(Qt.UserRole, ALL_NOTES)
        self.folder_list.addItem(all_item)

        unfiled_item = QListWidgetItem("Unfiled")
        unfiled_item.setData(Qt.UserRole, None)
        self.folder_list.addItem(unfiled_item)

        for folder in folders:
            item = QListWidgetItem(folder.name)
            item.setData(Qt.UserRole, folder.id)
            self.folder_list.addItem(item)

        self.folder_list.blockSignals(False)
        self.folder_list.setCurrentItem(all_item)

    def refresh_tags(self, tags: list[Tag]) -> None:
        self.tag_list.blockSignals(True)
        self.tag_list.clear()

        for tag in tags:
            item = QListWidgetItem(f"#{tag.name}")
            item.setData(Qt.UserRole, tag.id)
            self.tag_list.addItem(item)

        self.tag_list.blockSignals(False)

    def clear_tag_selection(self) -> None:
        self.tag_list.clearSelection()
        self.tag_list.setCurrentItem(None)

    def _on_new_folder_clicked(self) -> None:
        name, ok = QInputDialog.getText(self, "New Folder", "Folder name:")
        if ok and name.strip():
            self.new_folder_requested.emit(name.strip())

    def _on_folder_changed(self, current: QListWidgetItem, _previous) -> None:
        if current is None:
            return
        self.folder_selected.emit(current.data(Qt.UserRole))

    def _on_tag_changed(self, current: QListWidgetItem, _previous) -> None:
        self.tag_selected.emit(current.data(Qt.UserRole) if current else None)

EOF

echo "Creating ui/widgets/search_bar.py..."
cat > ui/widgets/search_bar.py << 'EOF'
"""
SearchBarWidget — a single line edit that emits live search-as-you-type
events. Deliberately dumb: it doesn't know about FTS5 or NoteManager, it
just tells MainWindow "the text is now X" on every keystroke.
"""

from PySide6.QtCore import Signal
from PySide6.QtWidgets import QLineEdit


class SearchBarWidget(QLineEdit):
    search_changed = Signal(str)

    def __init__(self):
        super().__init__()
        self.setPlaceholderText("Search notes...")
        self.textChanged.connect(self.search_changed.emit)

EOF

echo "Updating core/models.py..."
cat > core/models.py << 'EOF'
"""
Domain models — plain dataclasses, zero dependencies on Qt or sqlite3.

WHY plain dataclasses instead of, say, dicts or Qt objects:
This is the object that flows through EVERY layer: repository -> manager ->
UI. If it were a raw dict, typos in key names (`note["titel"]`) would only
fail at runtime deep in the app. A dataclass gives autocomplete + type
checking. And keeping it Qt-free means core/note_manager.py is fully
unit-testable without ever importing PySide6.

We'll add Folder, Tag, ChecklistItem, Reminder to this file as we build
those features in later steps - no need to define them before we need them.
"""

from dataclasses import dataclass, field
from datetime import datetime


@dataclass
class Folder:
    id: int | None
    name: str
    parent_id: int | None = None
    created_at: datetime = field(default_factory=datetime.now)


@dataclass
class Tag:
    id: int | None
    name: str
    color: str | None = None


@dataclass
class Note:
    id: int | None
    title: str
    content: str = ""
    folder_id: int | None = None
    is_pinned: bool = False
    is_encrypted: bool = False
    note_type: str = "text"          # "text" | "checklist" (enforced properly in Step 6)
    created_at: datetime = field(default_factory=datetime.now)
    updated_at: datetime = field(default_factory=datetime.now)

EOF

echo "Updating core/note_manager.py..."
cat > core/note_manager.py << 'EOF'
"""
NoteManager — business logic layer for notes.

WHY this exists as a separate layer from NoteRepository:
NoteRepository will happily save a note with an empty title, or let you
"update" a note that was never created, because its job is ONLY persistence
- it doesn't know what a "valid" note is. That's not a flaw, it's a
boundary: validation and rules belong here, in the manager, not mixed into
SQL code.

This split pays off the moment requirements grow. Example: "pinned notes
should be capped at 5" is a business rule. It belongs in
NoteManager.pin_note(), not in NoteRepository.update() and definitely not
copy-pasted into every UI button handler that happens to touch pinning.

WHY methods raise ValueError instead of silently fixing bad input:
Silently trimming an empty title to "Untitled" hides bugs from the caller
(UI or tests). Raising forces the caller to explicitly decide how to
handle the invalid case - e.g. the UI can catch this and show a red
warning label next to the title field.
"""

from core.models import Note
from db.repositories.note_repository import NoteRepository


class NoteManager:
    def __init__(self, note_repository: NoteRepository):
        self._repo = note_repository

    def create_note(self, title: str, content: str = "", folder_id: int | None = None) -> Note:
        title = title.strip()
        if not title:
            raise ValueError("Note title cannot be empty")

        note = Note(id=None, title=title, content=content, folder_id=folder_id)
        return self._repo.add(note)

    def get_note(self, note_id: int) -> Note | None:
        return self._repo.get_by_id(note_id)

    def list_notes(self) -> list[Note]:
        return self._repo.list_all()

    def list_notes_in_folder(self, folder_id: int | None) -> list[Note]:
        return self._repo.list_by_folder(folder_id)

    def search_notes(self, query: str) -> list[Note]:
        return self._repo.search(query)

    def update_note_content(self, note_id: int, title: str | None = None, content: str | None = None) -> Note:
        """Partial update: pass only the fields you want to change.
        WHY partial rather than requiring a full Note object: this is what
        autosave (Step 6) and the editor widget will call on every keystroke
        pause - they shouldn't need to reconstruct the entire Note just to
        change the content field."""
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        if title is not None:
            title = title.strip()
            if not title:
                raise ValueError("Note title cannot be empty")
            note.title = title

        if content is not None:
            note.content = content

        return self._repo.update(note)

    def delete_note(self, note_id: int) -> None:
        self._repo.delete(note_id)

    def toggle_pin(self, note_id: int) -> Note:
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.is_pinned = not note.is_pinned
        return self._repo.update(note)

    def move_note_to_folder(self, note_id: int, folder_id: int | None) -> Note:
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.folder_id = folder_id
        return self._repo.update(note)

EOF

echo "Updating db/repositories/note_repository.py..."
cat > db/repositories/note_repository.py << 'EOF'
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

EOF

echo "Updating ui/widgets/note_editor.py..."
cat > ui/widgets/note_editor.py << 'EOF'
"""
NoteEditorWidget — title field + content area for the currently selected note.

WHY it emits signals instead of calling NoteManager directly:
This widget shouldn't know NoteManager exists. Its only job is "let the user
type, and tell whoever's listening when something changed." MainWindow is
the one that owns the NoteManager and decides what "content_changed" means
(right now: save immediately - Step 6 will make this debounced autosave
instead, and this widget won't need to change AT ALL for that).
"""

from PySide6.QtCore import Signal
from PySide6.QtWidgets import QLineEdit, QTextEdit, QVBoxLayout, QWidget

from core.models import Note


class NoteEditorWidget(QWidget):
    title_changed = Signal(str)
    content_changed = Signal(str)
    tags_changed = Signal(list)  # list[str] - tag names typed by the user

    def __init__(self):
        super().__init__()
        self._current_note: Note | None = None
        self._loading = False  # guards against emitting signals while we're
                                # programmatically filling the fields (see
                                # load_note) - otherwise loading a note would
                                # look like "the user edited it"

        self.title_field = QLineEdit()
        self.title_field.setPlaceholderText("Note title...")
        self.title_field.textChanged.connect(self._on_title_changed)

        self.tags_field = QLineEdit()
        self.tags_field.setPlaceholderText("Tags, comma separated (e.g. school, project)")
        self.tags_field.editingFinished.connect(self._on_tags_edited)

        self.content_field = QTextEdit()
        self.content_field.setPlaceholderText("Write your note here...")
        self.content_field.textChanged.connect(self._on_content_changed)

        layout = QVBoxLayout(self)
        layout.addWidget(self.title_field)
        layout.addWidget(self.tags_field)
        layout.addWidget(self.content_field)

        self.set_enabled(False)  # nothing selected yet on startup

    def load_note(self, note: Note, tag_names: list[str] | None = None) -> None:
        self._loading = True
        self._current_note = note
        self.title_field.setText(note.title)
        self.content_field.setPlainText(note.content)
        self.tags_field.setText(", ".join(tag_names or []))
        self._loading = False
        self.set_enabled(True)

    def clear(self) -> None:
        self._loading = True
        self._current_note = None
        self.title_field.clear()
        self.content_field.clear()
        self.tags_field.clear()
        self._loading = False
        self.set_enabled(False)

    def set_enabled(self, enabled: bool) -> None:
        self.title_field.setEnabled(enabled)
        self.content_field.setEnabled(enabled)
        self.tags_field.setEnabled(enabled)

    def _on_title_changed(self, text: str) -> None:
        if not self._loading:
            self.title_changed.emit(text)

    def _on_content_changed(self) -> None:
        if not self._loading:
            self.content_changed.emit(self.content_field.toPlainText())

    def _on_tags_edited(self) -> None:
        # WHY editingFinished (fires on Enter/focus-loss) instead of
        # textChanged for tags: re-parsing "school, proj" into tags on
        # every single keystroke would create a half-typed tag ("proj")
        # as a real tag in the database before the user finishes typing.
        # Waiting until they're done editing avoids junk tags.
        if self._loading:
            return
        raw = self.tags_field.text()
        names = [name.strip() for name in raw.split(",") if name.strip()]
        self.tags_changed.emit(names)

EOF

echo "Updating ui/main_window.py..."
cat > ui/main_window.py << 'EOF'
"""
MainWindow — assembles the UI and wires it to NoteManager, FolderManager,
and TagManager.

WHY three managers instead of one "AppManager" god object:
Each manager still only knows its own domain (notes / folders / tags).
MainWindow is the one place allowed to coordinate across all three - e.g.
"when a folder is selected, ask NoteManager for notes in it" is
coordination logic, which is exactly MainWindow's job, not any manager's.

WHY filter state (folder/tag/search) lives in MainWindow as plain
attributes instead of, say, being recomputed from widget state every time:
Three independent inputs (folder click, tag click, search typing) all need
to agree on "what notes are currently shown." Keeping the resolved state
as a couple of attributes and having ONE method (_apply_filters) decide
what to display keeps that logic in one place instead of scattered across
three signal handlers, each re-deriving it slightly differently.
"""

from PySide6.QtWidgets import (
    QHBoxLayout,
    QMainWindow,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

import config
from core.folder_manager import FolderManager
from core.models import Note
from core.note_manager import NoteManager
from core.tag_manager import TagManager
from ui.widgets.note_editor import NoteEditorWidget
from ui.widgets.note_list import NoteListWidget
from ui.widgets.search_bar import SearchBarWidget
from ui.widgets.sidebar import ALL_NOTES, SidebarWidget


class MainWindow(QMainWindow):
    def __init__(
        self,
        note_manager: NoteManager,
        folder_manager: FolderManager,
        tag_manager: TagManager,
    ):
        super().__init__()
        self._note_manager = note_manager
        self._folder_manager = folder_manager
        self._tag_manager = tag_manager

        self._selected_note_id: int | None = None
        self._active_folder_filter: object = ALL_NOTES  # ALL_NOTES | None | int
        self._active_tag_filter: int | None = None
        self._active_search: str = ""

        self.setWindowTitle(config.APP_NAME)
        self.resize(1150, 650)

        self._build_ui()
        self._connect_signals()
        self._reload_sidebar()
        self._apply_filters()

    def _build_ui(self) -> None:
        self.sidebar = SidebarWidget()
        self.search_bar = SearchBarWidget()
        self.note_list = NoteListWidget()
        self.note_editor = NoteEditorWidget()

        self.new_button = QPushButton("+ New Note")
        self.delete_button = QPushButton("Delete Note")
        self.delete_button.setEnabled(False)

        note_column_layout = QVBoxLayout()
        note_column_layout.addWidget(self.search_bar)
        note_column_layout.addWidget(self.new_button)
        note_column_layout.addWidget(self.note_list)
        note_column_layout.addWidget(self.delete_button)

        note_column = QWidget()
        note_column.setLayout(note_column_layout)
        note_column.setFixedWidth(280)

        self.sidebar.setFixedWidth(200)

        central_layout = QHBoxLayout()
        central_layout.addWidget(self.sidebar)
        central_layout.addWidget(note_column)
        central_layout.addWidget(self.note_editor, stretch=1)

        central = QWidget()
        central.setLayout(central_layout)
        self.setCentralWidget(central)

    def _connect_signals(self) -> None:
        self.new_button.clicked.connect(self._on_new_note_clicked)
        self.delete_button.clicked.connect(self._on_delete_clicked)
        self.note_list.note_selected.connect(self._on_note_selected)
        self.note_editor.title_changed.connect(self._on_title_changed)
        self.note_editor.content_changed.connect(self._on_content_changed)
        self.note_editor.tags_changed.connect(self._on_tags_changed)

        self.sidebar.folder_selected.connect(self._on_folder_filter_changed)
        self.sidebar.tag_selected.connect(self._on_tag_filter_changed)
        self.sidebar.new_folder_requested.connect(self._on_new_folder_requested)

        self.search_bar.search_changed.connect(self._on_search_changed)

    # --- event handlers: notes ------------------------------------------

    def _on_new_note_clicked(self) -> None:
        folder_id = self._active_folder_filter if self._active_folder_filter != ALL_NOTES else None
        note = self._note_manager.create_note(title="Untitled note", folder_id=folder_id)
        self._apply_filters()
        self._select_note(note)

    def _on_delete_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.delete_note(self._selected_note_id)
        self._selected_note_id = None
        self.note_editor.clear()
        self.delete_button.setEnabled(False)
        self._apply_filters()

    def _on_note_selected(self, note: Note) -> None:
        self._select_note(note)

    def _on_title_changed(self, new_title: str) -> None:
        if self._selected_note_id is None:
            return
        try:
            self._note_manager.update_note_content(self._selected_note_id, title=new_title)
            self._apply_filters(keep_selection=True)
        except ValueError:
            pass  # empty title mid-edit: don't persist yet, don't nag the user

    def _on_content_changed(self, new_content: str) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.update_note_content(self._selected_note_id, content=new_content)

    def _on_tags_changed(self, tag_names: list[str]) -> None:
        if self._selected_note_id is None:
            return
        self._tag_manager.set_tags_for_note(self._selected_note_id, tag_names)
        self._reload_sidebar(keep_folder_selection=True)  # new tags may need to appear in the tag list

    # --- event handlers: filters -----------------------------------------

    def _on_folder_filter_changed(self, folder_filter: object) -> None:
        self._active_folder_filter = folder_filter
        self.sidebar.clear_tag_selection()
        self._active_tag_filter = None
        self._apply_filters()

    def _on_tag_filter_changed(self, tag_id: int | None) -> None:
        self._active_tag_filter = tag_id
        self._apply_filters()

    def _on_search_changed(self, text: str) -> None:
        self._active_search = text
        self._apply_filters()

    def _on_new_folder_requested(self, name: str) -> None:
        self._folder_manager.create_folder(name)
        self._reload_sidebar()

    # --- helpers ----------------------------------------------------------

    def _select_note(self, note: Note) -> None:
        self._selected_note_id = note.id
        tag_names = [t.name for t in self._tag_manager.tags_for_note(note.id)]
        self.note_editor.load_note(note, tag_names)
        self.delete_button.setEnabled(True)

    def _apply_filters(self, keep_selection: bool = False) -> None:
        """The single place that decides 'which notes are currently
        visible,' given search text + folder filter + tag filter. Search
        takes priority over folder/tag - typing in the search box searches
        everywhere, not just the currently open folder, which matches how
        search behaves in every note app users already know."""
        if self._active_search.strip():
            notes = self._note_manager.search_notes(self._active_search)
        elif self._active_tag_filter is not None:
            note_ids = set(self._tag_manager.note_ids_for_tag(self._active_tag_filter))
            notes = [n for n in self._note_manager.list_notes() if n.id in note_ids]
        elif self._active_folder_filter == ALL_NOTES:
            notes = self._note_manager.list_notes()
        else:
            notes = self._note_manager.list_notes_in_folder(self._active_folder_filter)

        self.note_list.refresh(notes)

        if not keep_selection:
            self._selected_note_id = None
            self.note_editor.clear()
            self.delete_button.setEnabled(False)

    def _reload_sidebar(self, keep_folder_selection: bool = False) -> None:
        self.sidebar.refresh_tags(self._tag_manager.list_all_tags())
        if not keep_folder_selection:
            self.sidebar.refresh_folders(self._folder_manager.list_folders())

EOF

echo "Updating main.py..."
cat > main.py << 'EOF'
"""
Application entrypoint.

WHY main.py stays this thin:
This file's only job is to build the dependency chain (Database ->
NoteRepository -> NoteManager -> MainWindow) and start the Qt event loop.
It should NEVER contain business logic - if you find yourself writing
"if note.is_pinned" here, that logic belongs in core/note_manager.py
instead.

WHY the wiring happens here and nowhere else:
This is the ONE place in the whole app that knows about every layer at
once (db, core, ui). Every other file only knows about the layer directly
below it. That's what makes each layer independently testable - and it
means "how is everything connected" has exactly one place to look.
"""

import sys

from PySide6.QtWidgets import QApplication

import config
from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.folder_repository import FolderRepository
from db.repositories.note_repository import NoteRepository
from db.repositories.tag_repository import TagRepository
from ui.main_window import MainWindow


def ensure_data_dir_exists() -> None:
    """Create the app's data folder on first run. Lives here (not in
    config.py) because config.py should only compute paths, never perform
    filesystem side effects - that keeps it safe to import from tests."""
    config.DATA_DIR.mkdir(parents=True, exist_ok=True)


def main() -> None:
    ensure_data_dir_exists()

    database = Database()  # defaults to the real on-disk DB from config.py
    conn = database.connect()

    note_manager = NoteManager(NoteRepository(conn))
    folder_manager = FolderManager(FolderRepository(conn))
    tag_manager = TagManager(TagRepository(conn))

    app = QApplication(sys.argv)
    window = MainWindow(note_manager, folder_manager, tag_manager)
    window.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()


EOF

echo "Updating tests/conftest.py..."
cat > tests/conftest.py << 'EOF'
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

from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.folder_repository import FolderRepository
from db.repositories.note_repository import NoteRepository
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

EOF

echo "Creating tests/test_folder_manager.py..."
cat > tests/test_folder_manager.py << 'EOF'
import pytest


def test_create_folder_succeeds(folder_manager):
    folder = folder_manager.create_folder("Cybersecurity")
    assert folder.id is not None
    assert folder.name == "Cybersecurity"


def test_create_folder_rejects_empty_name(folder_manager):
    with pytest.raises(ValueError):
        folder_manager.create_folder("   ")


def test_rename_folder(folder_manager):
    folder = folder_manager.create_folder("Old name")
    renamed = folder_manager.rename_folder(folder.id, "New name")
    assert renamed.name == "New name"


def test_list_folders_returns_alphabetical(folder_manager):
    folder_manager.create_folder("Zebra")
    folder_manager.create_folder("Apple")

    folders = folder_manager.list_folders()

    assert [f.name for f in folders] == ["Apple", "Zebra"]


def test_delete_folder(folder_manager):
    folder = folder_manager.create_folder("Temporary")
    folder_manager.delete_folder(folder.id)
    assert folder_manager.list_folders() == []

EOF

echo "Creating tests/test_tag_manager.py..."
cat > tests/test_tag_manager.py << 'EOF'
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

EOF

echo "Creating tests/test_search_and_folders.py..."
cat > tests/test_search_and_folders.py << 'EOF'
def test_search_finds_matching_title(note_manager):
    note_manager.create_note(title="Bandit level 12 writeup", content="base64 decoding")
    note_manager.create_note(title="Grocery list", content="milk eggs bread")

    results = note_manager.search_notes("bandit")

    assert len(results) == 1
    assert results[0].title == "Bandit level 12 writeup"


def test_search_finds_matching_content(note_manager):
    note_manager.create_note(title="Untitled", content="xxd and base64 tricks")

    results = note_manager.search_notes("xxd")

    assert len(results) == 1


def test_search_supports_prefix_matching(note_manager):
    note_manager.create_note(title="Bandit level 20", content="setuid trick")

    # typing "band" should already find "Bandit..." - live search-as-you-type
    results = note_manager.search_notes("band")

    assert len(results) == 1


def test_search_empty_query_returns_nothing(note_manager):
    note_manager.create_note(title="Some note")
    assert note_manager.search_notes("") == []
    assert note_manager.search_notes("   ") == []


def test_search_updates_after_edit(note_manager):
    note = note_manager.create_note(title="Original title", content="original content")
    assert note_manager.search_notes("original") != []

    note_manager.update_note_content(note.id, title="Renamed", content="different words")

    assert note_manager.search_notes("original") == []
    assert len(note_manager.search_notes("renamed")) == 1


def test_list_notes_in_folder_filters_correctly(note_manager, folder_manager):
    folder = folder_manager.create_folder("Cybersecurity")
    note_manager.create_note(title="In folder", folder_id=folder.id)
    note_manager.create_note(title="Unfiled note")

    in_folder = note_manager.list_notes_in_folder(folder.id)
    unfiled = note_manager.list_notes_in_folder(None)

    assert [n.title for n in in_folder] == ["In folder"]
    assert [n.title for n in unfiled] == ["Unfiled note"]


def test_move_note_to_folder(note_manager, folder_manager):
    folder = folder_manager.create_folder("Cybersecurity")
    note = note_manager.create_note(title="Some note")

    note_manager.move_note_to_folder(note.id, folder.id)

    assert note_manager.list_notes_in_folder(folder.id)[0].id == note.id

EOF

echo ""
echo "Done! Now run:"
echo "  python -m pytest tests/ -v"
echo "  python main.py"
