#!/bin/bash
# Run this from inside your advanced_note_app repo folder:
#   bash apply_step6.sh
set -e

echo "Creating core/checklist_manager.py..."
cat > core/checklist_manager.py << 'EOF'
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

EOF

echo "Creating db/repositories/checklist_repository.py..."
cat > db/repositories/checklist_repository.py << 'EOF'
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

EOF

echo "Creating ui/widgets/checklist_widget.py..."
cat > ui/widgets/checklist_widget.py << 'EOF'
"""
ChecklistWidget — renders a note's checklist items as real checkboxes with
an "add item" field at the bottom.

WHY this is a separate widget from NoteEditorWidget rather than one giant
widget handling both text and checklist notes:
A text note and a checklist note have fundamentally different content
shapes (one big string vs. a list of discrete items). Cramming both into
one widget would mean a pile of "if note_type == checklist" branches
scattered through the code. Instead, MainWindow just shows whichever
widget matches the note's type - each widget stays simple and only knows
about its own shape of data.

WHY each row is rebuilt from scratch on every load_items() call instead of
being individually updated:
Checklists are small (tens of items, not thousands), so the simplicity of
"clear everything, redraw everything" outweighs the performance cost. If
checklists ever need to hold hundreds of items, this would be worth
revisiting with a proper QAbstractListModel like note_list.py already
does for notes.
"""

from PySide6.QtCore import Signal
from PySide6.QtWidgets import (
    QCheckBox,
    QHBoxLayout,
    QLineEdit,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from core.models import ChecklistItem


class ChecklistWidget(QWidget):
    item_added = Signal(str)                # text of new item
    item_toggled = Signal(int)               # item_id
    item_text_edited = Signal(int, str)      # item_id, new_text
    item_deleted = Signal(int)               # item_id

    def __init__(self):
        super().__init__()
        self._loading = False

        self.items_layout = QVBoxLayout()

        self.new_item_field = QLineEdit()
        self.new_item_field.setPlaceholderText("Add an item and press Enter...")
        self.new_item_field.returnPressed.connect(self._on_new_item_submitted)

        outer_layout = QVBoxLayout(self)
        outer_layout.addLayout(self.items_layout)
        outer_layout.addWidget(self.new_item_field)
        outer_layout.addStretch()

    def load_items(self, items: list[ChecklistItem]) -> None:
        self._loading = True
        self._clear_rows()
        for item in items:
            self._add_row(item)
        self._loading = False

    def clear(self) -> None:
        self._loading = True
        self._clear_rows()
        self._loading = False

    def _add_row(self, item: ChecklistItem) -> None:
        checkbox = QCheckBox()
        checkbox.setChecked(item.is_checked)
        checkbox.stateChanged.connect(lambda _state, item_id=item.id: self._on_toggle(item_id))

        text_field = QLineEdit(item.text)
        text_field.editingFinished.connect(
            lambda item_id=item.id, field=text_field: self._on_text_edited(item_id, field)
        )

        delete_button = QPushButton("✕")
        delete_button.setFixedWidth(28)
        delete_button.clicked.connect(lambda _checked=False, item_id=item.id: self.item_deleted.emit(item_id))

        row = QHBoxLayout()
        row.addWidget(checkbox)
        row.addWidget(text_field, stretch=1)
        row.addWidget(delete_button)
        self.items_layout.addLayout(row)

    def _clear_rows(self) -> None:
        while self.items_layout.count():
            child_layout = self.items_layout.takeAt(0)
            if child_layout.layout() is not None:
                self._delete_layout(child_layout.layout())

    @staticmethod
    def _delete_layout(layout) -> None:
        while layout.count():
            item = layout.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.deleteLater()

    def _on_new_item_submitted(self) -> None:
        text = self.new_item_field.text().strip()
        if text:
            self.item_added.emit(text)
            self.new_item_field.clear()

    def _on_toggle(self, item_id: int) -> None:
        if not self._loading:
            self.item_toggled.emit(item_id)

    def _on_text_edited(self, item_id: int, field: QLineEdit) -> None:
        if not self._loading:
            self.item_text_edited.emit(item_id, field.text())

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
class ChecklistItem:
    id: int | None
    note_id: int
    text: str
    is_checked: bool = False
    position: int = 0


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

    def create_note(
        self,
        title: str,
        content: str = "",
        folder_id: int | None = None,
        note_type: str = "text",
    ) -> Note:
        title = title.strip()
        if not title:
            raise ValueError("Note title cannot be empty")
        if note_type not in ("text", "checklist"):
            raise ValueError(f"Invalid note_type: {note_type}")

        note = Note(id=None, title=title, content=content, folder_id=folder_id, note_type=note_type)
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

echo "Updating ui/widgets/note_editor.py..."
cat > ui/widgets/note_editor.py << 'EOF'
"""
NoteEditorWidget — title + tags always visible, plus either a markdown
text body or a checklist body depending on the note's type.

WHY content autosave is debounced with a QTimer instead of saving on
every keystroke (like Step 4 originally did):
Saving to SQLite on every single keystroke works, but it's wasteful - a
50-word note triggers ~250 database writes. A debounce timer collects
keystrokes and only fires content_changed once typing pauses (600ms of
silence). This is the same pattern real note apps (Notion, Obsidian) use,
and it's what "autosave" in the architecture doc's Advanced Features
actually refers to - not "save every character," but "never lose work
without spamming the disk." The status label gives the user visible proof
it's happening, which matters psychologically even more than the
performance win.

WHY markdown preview is a separate read-only QTextBrowser behind a
QStackedWidget, not rendered in the same QTextEdit the user types in:
QTextEdit can render markdown (setMarkdown), but doing that in the same
widget the user edits would destroy their raw markdown source the moment
they toggle back - QTextEdit doesn't round-trip "rendered rich text" back
to "the exact markdown that produced it." Keeping a separate editable
plain-text widget (source of truth) and a separate read-only rendered
widget (a view, rebuilt from that source on toggle) avoids ever losing or
mangling what the user actually typed.
"""

from PySide6.QtCore import QTimer, Signal
from PySide6.QtWidgets import (
    QHBoxLayout,
    QLineEdit,
    QPushButton,
    QStackedWidget,
    QTextBrowser,
    QTextEdit,
    QVBoxLayout,
    QWidget,
)

from core.models import ChecklistItem, Note
from ui.widgets.checklist_widget import ChecklistWidget

AUTOSAVE_DEBOUNCE_MS = 600

_TEXT_PAGE = 0
_CHECKLIST_PAGE = 1

_EDIT_MODE = 0
_PREVIEW_MODE = 1


class NoteEditorWidget(QWidget):
    title_changed = Signal(str)
    content_changed = Signal(str)
    tags_changed = Signal(list)          # list[str]
    checklist_item_added = Signal(str)
    checklist_item_toggled = Signal(int)
    checklist_item_text_edited = Signal(int, str)
    checklist_item_deleted = Signal(int)

    def __init__(self):
        super().__init__()
        self._loading = False
        self._current_note: Note | None = None

        self.title_field = QLineEdit()
        self.title_field.setPlaceholderText("Note title...")
        self.title_field.textChanged.connect(self._on_title_changed)

        self.tags_field = QLineEdit()
        self.tags_field.setPlaceholderText("Tags, comma separated (e.g. school, project)")
        self.tags_field.editingFinished.connect(self._on_tags_edited)

        self.save_status_label = QLineEdit()
        self.save_status_label.setReadOnly(True)
        self.save_status_label.setFrame(False)
        self.save_status_label.setFixedWidth(90)

        self.preview_toggle_button = QPushButton("Preview")
        self.preview_toggle_button.setCheckable(True)
        self.preview_toggle_button.toggled.connect(self._on_preview_toggled)

        status_row = QHBoxLayout()
        status_row.addWidget(self.preview_toggle_button)
        status_row.addStretch()
        status_row.addWidget(self.save_status_label)

        # --- text note body: edit / preview stack ---
        self.content_field = QTextEdit()
        self.content_field.setPlaceholderText("Write your note here (markdown supported)...")
        self.content_field.textChanged.connect(self._on_content_edited)

        self.preview_browser = QTextBrowser()
        self.preview_browser.setReadOnly(True)

        self.body_stack = QStackedWidget()
        self.body_stack.addWidget(self.content_field)   # _EDIT_MODE
        self.body_stack.addWidget(self.preview_browser)  # _PREVIEW_MODE

        # --- checklist note body ---
        self.checklist_widget = ChecklistWidget()
        self.checklist_widget.item_added.connect(self.checklist_item_added.emit)
        self.checklist_widget.item_toggled.connect(self.checklist_item_toggled.emit)
        self.checklist_widget.item_text_edited.connect(self.checklist_item_text_edited.emit)
        self.checklist_widget.item_deleted.connect(self.checklist_item_deleted.emit)

        # --- switches between the two note-type bodies above ---
        self.type_stack = QStackedWidget()
        self.type_stack.addWidget(self.body_stack)         # _TEXT_PAGE
        self.type_stack.addWidget(self.checklist_widget)   # _CHECKLIST_PAGE

        layout = QVBoxLayout(self)
        layout.addWidget(self.title_field)
        layout.addWidget(self.tags_field)
        layout.addLayout(status_row)
        layout.addWidget(self.type_stack)

        self._autosave_timer = QTimer(self)
        self._autosave_timer.setSingleShot(True)
        self._autosave_timer.setInterval(AUTOSAVE_DEBOUNCE_MS)
        self._autosave_timer.timeout.connect(self._emit_content_changed)

        self.set_enabled(False)

    # --- loading / clearing -------------------------------------------

    def load_note(
        self,
        note: Note,
        tag_names: list[str] | None = None,
        checklist_items: list[ChecklistItem] | None = None,
    ) -> None:
        self._loading = True
        self._current_note = note

        self.title_field.setText(note.title)
        self.tags_field.setText(", ".join(tag_names or []))

        if note.note_type == "checklist":
            self.type_stack.setCurrentIndex(_CHECKLIST_PAGE)
            self.checklist_widget.load_items(checklist_items or [])
            self.preview_toggle_button.setVisible(False)
        else:
            self.type_stack.setCurrentIndex(_TEXT_PAGE)
            self.content_field.setPlainText(note.content)
            self.preview_toggle_button.setVisible(True)
            self.preview_toggle_button.setChecked(False)
            self.body_stack.setCurrentIndex(_EDIT_MODE)

        self._set_status("")
        self._loading = False
        self.set_enabled(True)

    def clear(self) -> None:
        self._loading = True
        self._current_note = None
        self.title_field.clear()
        self.tags_field.clear()
        self.content_field.clear()
        self.checklist_widget.clear()
        self._set_status("")
        self._loading = False
        self.set_enabled(False)

    def set_enabled(self, enabled: bool) -> None:
        self.title_field.setEnabled(enabled)
        self.tags_field.setEnabled(enabled)
        self.content_field.setEnabled(enabled)
        self.checklist_widget.setEnabled(enabled)
        self.preview_toggle_button.setEnabled(enabled)

    # --- title / tags ----------------------------------------------------

    def _on_title_changed(self, text: str) -> None:
        if not self._loading:
            self.title_changed.emit(text)

    def _on_tags_edited(self) -> None:
        # editingFinished (not textChanged) so we don't create a half-typed
        # tag as real DB rows while the user is still typing it.
        if self._loading:
            return
        raw = self.tags_field.text()
        names = [name.strip() for name in raw.split(",") if name.strip()]
        self.tags_changed.emit(names)

    # --- content autosave --------------------------------------------------

    def _on_content_edited(self) -> None:
        if self._loading:
            return
        self._set_status("Typing...")
        self._autosave_timer.start()  # restarts the countdown on every keystroke

    def _emit_content_changed(self) -> None:
        self.content_changed.emit(self.content_field.toPlainText())
        self._set_status("Saved ✓")

    def _set_status(self, text: str) -> None:
        self.save_status_label.setText(text)

    # --- markdown preview -----------------------------------------------

    def _on_preview_toggled(self, checked: bool) -> None:
        if checked:
            # Flush any pending debounced edit immediately - the user
            # shouldn't see a stale preview just because they toggled
            # before the 600ms window elapsed.
            if self._autosave_timer.isActive():
                self._autosave_timer.stop()
                self._emit_content_changed()
            self.preview_browser.setMarkdown(self.content_field.toPlainText())
            self.body_stack.setCurrentIndex(_PREVIEW_MODE)
            self.preview_toggle_button.setText("Edit")
        else:
            self.body_stack.setCurrentIndex(_EDIT_MODE)
            self.preview_toggle_button.setText("Preview")

EOF

echo "Updating ui/main_window.py..."
cat > ui/main_window.py << 'EOF'
"""
MainWindow — assembles the UI and wires it to NoteManager, FolderManager,
TagManager, and ChecklistManager.

WHY checklist item signals are re-emitted through NoteEditorWidget instead
of MainWindow reaching directly into editor.checklist_widget:
MainWindow already only talks to NoteEditorWidget's public signals, never
its internal children. If checklist_widget were reached into directly,
NoteEditorWidget's internal layout would leak into MainWindow, making it
harder to change ChecklistWidget's internals later without also touching
MainWindow. This is the same encapsulation principle as note_list.py
wrapping QListView instead of MainWindow touching a raw QAbstractListModel.
"""

from PySide6.QtWidgets import (
    QHBoxLayout,
    QMainWindow,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

import config
from core.checklist_manager import ChecklistManager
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
        checklist_manager: ChecklistManager,
    ):
        super().__init__()
        self._note_manager = note_manager
        self._folder_manager = folder_manager
        self._tag_manager = tag_manager
        self._checklist_manager = checklist_manager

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

        self.new_note_button = QPushButton("+ New Note")
        self.new_checklist_button = QPushButton("+ New Checklist")
        self.pin_button = QPushButton("📌 Pin")
        self.pin_button.setEnabled(False)
        self.delete_button = QPushButton("Delete Note")
        self.delete_button.setEnabled(False)

        note_column_layout = QVBoxLayout()
        note_column_layout.addWidget(self.search_bar)
        note_column_layout.addWidget(self.new_note_button)
        note_column_layout.addWidget(self.new_checklist_button)
        note_column_layout.addWidget(self.note_list)
        note_column_layout.addWidget(self.pin_button)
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
        self.new_note_button.clicked.connect(self._on_new_note_clicked)
        self.new_checklist_button.clicked.connect(self._on_new_checklist_clicked)
        self.pin_button.clicked.connect(self._on_pin_clicked)
        self.delete_button.clicked.connect(self._on_delete_clicked)
        self.note_list.note_selected.connect(self._on_note_selected)

        self.note_editor.title_changed.connect(self._on_title_changed)
        self.note_editor.content_changed.connect(self._on_content_changed)
        self.note_editor.tags_changed.connect(self._on_tags_changed)
        self.note_editor.checklist_item_added.connect(self._on_checklist_item_added)
        self.note_editor.checklist_item_toggled.connect(self._on_checklist_item_toggled)
        self.note_editor.checklist_item_text_edited.connect(self._on_checklist_item_text_edited)
        self.note_editor.checklist_item_deleted.connect(self._on_checklist_item_deleted)

        self.sidebar.folder_selected.connect(self._on_folder_filter_changed)
        self.sidebar.tag_selected.connect(self._on_tag_filter_changed)
        self.sidebar.new_folder_requested.connect(self._on_new_folder_requested)

        self.search_bar.search_changed.connect(self._on_search_changed)

    # --- event handlers: notes ------------------------------------------

    def _on_new_note_clicked(self) -> None:
        self._create_note(note_type="text")

    def _on_new_checklist_clicked(self) -> None:
        self._create_note(note_type="checklist")

    def _create_note(self, note_type: str) -> None:
        folder_id = self._active_folder_filter if self._active_folder_filter != ALL_NOTES else None
        title = "Untitled note" if note_type == "text" else "Untitled checklist"
        note = self._note_manager.create_note(title=title, folder_id=folder_id, note_type=note_type)
        self._apply_filters()
        self._select_note(note)

    def _on_delete_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.delete_note(self._selected_note_id)
        self._selected_note_id = None
        self.note_editor.clear()
        self.pin_button.setEnabled(False)
        self.delete_button.setEnabled(False)
        self._apply_filters()

    def _on_pin_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        note = self._note_manager.toggle_pin(self._selected_note_id)
        self._update_pin_button_label(note.is_pinned)
        self._apply_filters(keep_selection=True)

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
        self._reload_sidebar(keep_folder_selection=True)

    # --- event handlers: checklist items ---------------------------------

    def _on_checklist_item_added(self, text: str) -> None:
        if self._selected_note_id is None:
            return
        self._checklist_manager.add_item(self._selected_note_id, text)
        self._refresh_checklist()

    def _on_checklist_item_toggled(self, item_id: int) -> None:
        self._checklist_manager.toggle_item(item_id)
        self._refresh_checklist()

    def _on_checklist_item_text_edited(self, item_id: int, new_text: str) -> None:
        try:
            self._checklist_manager.update_item_text(item_id, new_text)
        except ValueError:
            pass  # user cleared the text field - ignore rather than crash
        self._refresh_checklist()

    def _on_checklist_item_deleted(self, item_id: int) -> None:
        self._checklist_manager.delete_item(item_id)
        self._refresh_checklist()

    def _refresh_checklist(self) -> None:
        if self._selected_note_id is None:
            return
        items = self._checklist_manager.list_items(self._selected_note_id)
        self.note_editor.checklist_widget.load_items(items)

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
        checklist_items = (
            self._checklist_manager.list_items(note.id) if note.note_type == "checklist" else None
        )
        self.note_editor.load_note(note, tag_names, checklist_items)
        self.delete_button.setEnabled(True)
        self.pin_button.setEnabled(True)
        self._update_pin_button_label(note.is_pinned)

    def _update_pin_button_label(self, is_pinned: bool) -> None:
        self.pin_button.setText("📌 Unpin" if is_pinned else "📌 Pin")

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
            self.pin_button.setEnabled(False)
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
from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.checklist_repository import ChecklistRepository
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
    checklist_manager = ChecklistManager(ChecklistRepository(conn))

    app = QApplication(sys.argv)
    window = MainWindow(note_manager, folder_manager, tag_manager, checklist_manager)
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

from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.checklist_repository import ChecklistRepository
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


@pytest.fixture
def checklist_manager(db_connection):
    return ChecklistManager(ChecklistRepository(db_connection))

EOF

echo "Creating tests/test_checklist_manager.py..."
cat > tests/test_checklist_manager.py << 'EOF'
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

EOF

echo ""
echo "Done! Now run:"
echo "  python -m pytest tests/ -v"
echo "  python main.py"
